---
name: cloudflare-terraform
description: >-
  Gives Terraform scoped access to Cloudflare and manages zones and DNS records with the cloudflare provider v5.
  Use when creating Cloudflare API tokens for Terraform, minting account API tokens with the `cf` CLI,
  configuring the provider for one or several Cloudflare accounts, looking up zone IDs, verifying token access,
  or importing existing Cloudflare DNS records into Terraform.
---

# Terraform access to Cloudflare

Verified with `cf` 1.0.0-rc.6, Terraform 1.17.2 and `cloudflare/cloudflare` 5.29.0. Check `--help` and the
provider documentation for the installed versions.

## Choose the token

- Create one [account API token](https://developers.cloudflare.com/fundamentals/api/get-started/account-owned-tokens/)
  per Cloudflare account. It keeps working when its creator loses access. New tokens start with `cfat_`.
- Grant only the permission groups listed under **Accepted Permissions** on the provider documentation page of each
  resource and data source the configuration uses. DNS records need `Zone Read` and `DNS Write`.
- Scope zone permissions to every zone in the account so domains added later are covered:
  `{"com.cloudflare.api.account.<ACCOUNT_ID>": {"com.cloudflare.api.account.zone.*": "*"}}`.

## Mint tokens with `cf`

The OAuth session that creates a token needs `account_api_tokens:create` plus the scope of every permission group
the token grants. That scope is the group's dotted ID in `cf iam oauth-scopes list`: `Zone Read` is `zone.read`,
`DNS Write` is `dns.write`. The older `zone:read` and `dns_records:edit` scopes do not count; creation fails with
`[1001] The OAuth session does not include the scopes required for the requested permission groups`. Each sign-in
needs the user's approval in a browser, so request every scope at once:

```bash
cf auth login --force --scopes user:read account:read account_api_tokens:create zone.read dns.write
cf auth whoami | jq '.accounts[] | {id, name}'
```

`cf accounts` commands read the account from `CLOUDFLARE_ACCOUNT_ID`; they have no `--account-id` flag.
In an OAuth session `is_selectable` is `false` for every group, so only the create call checks permissions.

```bash
export CLOUDFLARE_ACCOUNT_ID=<ACCOUNT_ID>
cf accounts tokens list | jq '.[] | {name, status}'
cf accounts tokens permission-groups list \
  | jq '.[] | select(.name == "Zone Read" or .name == "DNS Write") | {id, name}'
```

The create response holds the only copy of the secret in `.value`. Preview the request, send stdout to a private
file, and never print it. Write tokens to their destination only after every create call has succeeded.

```bash
policies='[{"effect":"allow","permission_groups":[{"id":"<ZONE_READ_ID>"},{"id":"<DNS_WRITE_ID>"}],
  "resources":{"com.cloudflare.api.account.<ACCOUNT_ID>":{"com.cloudflare.api.account.zone.*":"*"}}}]'
cf accounts tokens create --name terraform-dns --policies "$policies" --dry-run
tmp=$(mktemp -d)
(umask 077; cf accounts tokens create --name terraform-dns --policies "$policies" > "$tmp/token.json") \
  && jq '{id, name, status, permissions: [.policies[].permission_groups[].name]}' "$tmp/token.json"
```

## Store the token

Terraform reads input variables from `TF_VAR_<name>`. On hosts provisioned by workspace-setup, put such
credentials in `~/.config/shell/env.d/<NN>-<service>.sh` with mode 0600 and one `export NAME='value'` line per
variable; every shell sources that directory. Check the file with `sh -n`, `bash -n` and `shellcheck`, then remove
the temporary directory. Shells that were already open need the file sourced again.

## Configure the provider

Use one aliased provider per account. Ephemeral variables (Terraform 1.10 and later) keep tokens out of state
and saved plans.

```hcl
terraform {
  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = ">= 5.29"
    }
  }
}

variable "cloudflare_api_token_personal" {
  type      = string
  sensitive = true
  ephemeral = true
}

provider "cloudflare" {
  alias     = "personal"
  api_token = var.cloudflare_api_token_personal
}

data "cloudflare_zones" "personal" {
  provider = cloudflare.personal
  account  = { id = "<ACCOUNT_ID>" }
}

locals {
  zone_id = { for z in data.cloudflare_zones.personal.result : z.name => z.id }
}

resource "cloudflare_dns_record" "www" {
  provider = cloudflare.personal
  zone_id  = local.zone_id["example.com"]
  name     = "www"
  type     = "CNAME"
  content  = "example.com"
  proxied  = true
  ttl      = 1 # automatic
}
```

Name the `provider` in every resource, data source and `import` block. Without it, Terraform uses the unaliased
configuration, which takes its token from `CLOUDFLARE_API_TOKEN` instead of the account's variable. Run Terraform
with `-input=false` so an unset variable fails instead of waiting at a prompt.

## Verify without changing anything

- Run `bash -lc 'terraform plan -input=false'` to prove a new shell loads the variables and each token lists its
  zones.
- Compare the zone count with `cf zones list --per-page 50`. `cf` prints one page, 20 items by default, and
  reports `result_info.total_count` on stderr.
- `GET https://api.cloudflare.com/client/v4/accounts/<ACCOUNT_ID>/tokens/verify` with the token returns
  `"status": "active"`.
- Reading `GET /zones/<ZONE_ID>/dns_records?per_page=1` with the token in every zone proves DNS access without a
  write.
- `terraform plan -input=false -out=check.tfplan && unzip -p check.tfplan | grep -c cfat_` prints `0` when the
  token stayed out of the saved plan. Delete `check.tfplan` afterwards.

## Import existing records

Records created outside Terraform are not in its state. Declaring one without importing it makes `apply` try to
create it again. Provider 5.29.0 has no list resources, so Terraform Search cannot find them; take the IDs from
the API instead:

```bash
CLOUDFLARE_ACCOUNT_ID=<ACCOUNT_ID> cf dns records list --zone example.com --per-page 100 \
  | jq -r '.[] | [.id, .type, .name] | @tsv'
```

```hcl
import {
  provider = cloudflare.personal
  to       = cloudflare_dns_record.www
  id       = "<ZONE_ID>/<RECORD_ID>"
}
```

`terraform plan -input=false -generate-config-out=generated.tf` writes a resource for each import block. Review
the generated resources, move them into the configuration, and apply only when the plan reports
`N to import, 0 to add, 0 to change, 0 to destroy`.

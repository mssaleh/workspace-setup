const fs = require('node:fs');
const { parse, modify, applyEdits } = require('jsonc-parser');

// `merge <destination> <source> [adopt]`: add the shipped rules the user has not
// set; with `adopt`, the shipped effects replace the user's.
const [action, destination, source, mode] = process.argv.slice(2);
const adopt = mode === 'adopt';
let text = fs.readFileSync(destination, 'utf8');
const errors = [];
const config = parse(text, errors, { allowTrailingComma: true });
if (errors.length || !config || Array.isArray(config) || typeof config !== 'object') {
  throw new Error('Invalid OpenCode configuration');
}
if (action === 'read') {
  process.stdout.write(JSON.stringify(config));
} else if (action === 'merge') {
  const baseline = JSON.parse(fs.readFileSync(source, 'utf8'));
  const set = (path, value) => {
    text = applyEdits(text, modify(text, path, value, {
      formattingOptions: { insertSpaces: true, tabSize: 2 },
    }));
  };
  if (!Object.hasOwn(config, '$schema')) set(['$schema'], baseline.$schema);
  const packageRules = Object.entries(baseline.permission.bash);
  if (Object.hasOwn(config, 'permissions')) {
    if (!Array.isArray(config.permissions)) throw new Error('OpenCode permissions must be an array');
    // OpenCode V2 uses the last matching rule, so a rule is appended, leaving
    // the others in their order. A resource the user already ruled on is theirs.
    for (const [resource, effect] of packageRules) {
      const last = config.permissions.findLast((entry) => entry?.action === 'shell' && entry.resource === resource);
      if (!last || (adopt && last.effect !== effect)) set(['permissions', -1], { action: 'shell', resource, effect });
    }
  } else {
    const permission = config.permission;
    if (typeof permission === 'string') set(['permission'], { '*': permission });
    const bash = permission && typeof permission === 'object' ? permission.bash : undefined;
    if (typeof bash === 'string') set(['permission', 'bash'], { '*': bash });
    for (const [command, policy] of packageRules) {
      const ruled = bash && typeof bash === 'object' && Object.hasOwn(bash, command);
      if (!ruled || (adopt && bash[command] !== policy)) set(['permission', 'bash', command], policy);
    }
  }
  process.stdout.write(text);
} else {
  throw new Error(`Unknown configuration operation: ${action}`);
}

// Port of WinGetCommandParser.swift. Pure and shell-free: the text is tokenized
// (honoring quotes) and never executed or interpolated anywhere.

export type Architecture = 'x64' | 'x86' | 'arm64' | 'neutral';
export type InstallerType = 'Msi' | 'Exe' | 'Msix' | 'MsixBundle' | 'Appx' | 'AppxBundle';

export interface ParsedWinGetCommand {
  packageId: string;
  version?: string;
  architecture?: Architecture;
  scope?: 'System' | 'User';
  locale?: string;
  installerType?: InstallerType;
  /** From `--override` (replaces the installer's silent switches). */
  installerArguments?: string;
  /** Understood flags with no effect on packaging, for display in the log. */
  ignoredFlags: string[];
}

export class WinGetCommandError extends Error {}

const ID_PATTERN = /^[A-Za-z0-9][A-Za-z0-9+-]*(\.[A-Za-z0-9][A-Za-z0-9+-]*)+$/;
export const isValidId = (id: string): boolean => id.length <= 255 && ID_PATTERN.test(id);

const IGNORED_VALUE_FLAGS = new Set([
  '--source', '-s', '--name', '--moniker', '--tag', '--command', '--log', '-o',
  '--custom', '--location', '-l', '--header', '--authentication-mode',
  '--authentication-account', '--download-directory', '-d', '--rename', '--manifest', '-m'
]);

const ARCHITECTURES: Architecture[] = ['x64', 'x86', 'arm64', 'neutral'];

function installerTypeFor(manifestValue: string): InstallerType | undefined {
  switch (manifestValue.toLowerCase()) {
    case 'msi': case 'wix': case 'burn': return 'Msi';
    case 'exe': case 'nullsoft': case 'inno': case 'portable': return 'Exe';
    case 'msix': return 'Msix';
    case 'msixbundle': return 'MsixBundle';
    case 'appx': return 'Appx';
    case 'appxbundle': return 'AppxBundle';
    default: return undefined;
  }
}

/** Splits on whitespace, honoring single and double quotes. `\` is not an escape. */
export function tokenize(input: string): string[] {
  const tokens: string[] = [];
  let current = '';
  let inToken = false;
  let quote: string | null = null;
  for (const ch of input) {
    if (quote) {
      if (ch === quote) quote = null; else current += ch;
    } else if (ch === '"' || ch === "'") {
      quote = ch; inToken = true;
    } else if (/\s/.test(ch)) {
      if (inToken) { tokens.push(current); current = ''; inToken = false; }
    } else {
      current += ch; inToken = true;
    }
  }
  if (quote) throw new WinGetCommandError('The command has an unterminated quote.');
  if (inToken) tokens.push(current);
  return tokens;
}

export function parseWinGetCommand(input: string): ParsedWinGetCommand {
  const tokens = tokenize(input);
  if (tokens.length === 0) {
    throw new WinGetCommandError('Enter a winget command, e.g. winget install -e --id Microsoft.VisualStudio.Professional');
  }
  if (['winget', 'winget.exe'].includes(tokens[0].toLowerCase())) tokens.shift();
  const verb = tokens[0];
  if (verb === undefined) throw new WinGetCommandError('Enter a winget command, e.g. winget install -e --id Microsoft.VisualStudio.Professional');
  if (!['install', 'add', 'download', 'upgrade', 'update'].includes(verb.toLowerCase())) {
    throw new WinGetCommandError(`Only "winget install", "winget upgrade" and "winget download" commands are supported (got "${verb}").`);
  }
  tokens.shift();

  let id: string | undefined;
  let positional: string | undefined;
  const result: ParsedWinGetCommand = { packageId: '', ignoredFlags: [] };
  let index = 0;

  // `--override` takes installer switches, which legitimately start with `-`
  // (e.g. --override "--quiet --wait"), so its value may begin with a dash.
  const valueFor = (flag: string, allowDash = false): string => {
    index += 1;
    const v = tokens[index];
    if (v === undefined || (!allowDash && v.startsWith('-') && v !== '-')) throw new WinGetCommandError(`${flag} requires a value.`);
    return v;
  };

  while (index < tokens.length) {
    const token = tokens[index];
    let flag = token;
    let inline: string | undefined;
    const eq = token.indexOf('=');
    if (token.startsWith('--') && eq >= 0) { flag = token.slice(0, eq); inline = token.slice(eq + 1); }
    const next = (): string => inline ?? valueFor(flag, flag.toLowerCase() === '--override');

    const lower = flag.toLowerCase();
    switch (lower) {
      case '--id': id = next(); break;
      case '-v': case '--version': result.version = next(); break;
      case '-a': case '--architecture': {
        const raw = next();
        const arch = ARCHITECTURES.find(a => a === raw.toLowerCase());
        if (!arch) throw new WinGetCommandError(`"${raw}" is not a supported value for ${flag}.`);
        result.architecture = arch; break;
      }
      case '--scope': {
        const raw = next().toLowerCase();
        if (raw === 'machine') result.scope = 'System';
        else if (raw === 'user') result.scope = 'User';
        else throw new WinGetCommandError(`"${raw}" is not a supported value for ${flag}.`);
        break;
      }
      case '--locale': result.locale = next(); break;
      case '--installer-type': {
        const raw = next();
        const type = installerTypeFor(raw);
        if (!type) throw new WinGetCommandError(`"${raw}" is not a supported value for ${flag}.`);
        result.installerType = type; break;
      }
      case '--override': result.installerArguments = next(); break;
      case '-e': case '--exact': break;
      default:
        if (IGNORED_VALUE_FLAGS.has(lower)) { next(); result.ignoredFlags.push(flag); }
        else if (lower.startsWith('-')) result.ignoredFlags.push(flag);
        else if (positional === undefined) positional = token; // `winget install Foo.Bar`
    }
    index += 1;
  }

  const candidate = id ?? positional;
  if (!candidate) throw new WinGetCommandError('No package ID found. Use --id <Publisher.Package>.');
  if (!isValidId(candidate)) throw new WinGetCommandError(`"${candidate}" is not a valid WinGet package ID (expected Publisher.Package).`);
  result.packageId = candidate;
  return result;
}

// 服务清单来源：磁盘扫描 + 小型状态文件。不再读取 apps.json。
// - brew 服务：~/.harmonybrew/opt/<formula>/sh.brew.*.service
// - 手工 unit：~/.config/daemonbox/units/*.service
// - exec 条目：~/.config/harbor/exec.d/<name>.json（一个服务一个文件）
// - 用户状态：~/.config/harbor/state.json（disabled / timers）
// - UI 设置：~/.config/harbor/settings.json（autoHideOnLaunch）
// 旧 apps.json 只在首次加载时迁移一次，随后改名为 apps.json.migrated，不再读取。
import fileIo from '@ohos.file.fs';

export interface TimerSpec {
  type?: string;
  onCalendar?: string;
  onUnitActiveSec?: number;
}
export interface AppEntry {
  name: string;
  enabled?: boolean;
  type?: string;
  unit?: string;
  bin?: string;
  args?: string[];
  log?: string;
  pidfile: string;
  env?: Record<string, string>;
  timer?: TimerSpec;
}
export interface AppsConfig {
  apps: AppEntry[];
  autoHideOnLaunch?: boolean;
}
export interface CleanupResult {
  disabled: string[];
  removed: string[];
  error: string;
}
interface HarborState {
  disabled?: string[];
  timers?: Record<string, TimerSpec>;
}
interface HarborSettings {
  autoHideOnLaunch?: boolean;
}
interface ExecEntry {
  name: string;
  bin: string;
  args?: string[];
  log?: string;
  env?: Record<string, string>;
}

const HOME = '/storage/Users/currentUser';
const BREW_OPT = HOME + '/.harmonybrew/opt/';
const MANUAL_UNITS = HOME + '/.config/daemonbox/units/';
const HARBOR_DIR = HOME + '/.config/harbor/';
const EXEC_DIR = HARBOR_DIR + 'exec.d/';
const STATE_PATH = HARBOR_DIR + 'state.json';
const SETTINGS_PATH = HARBOR_DIR + 'settings.json';
const LEGACY_PATH = HARBOR_DIR + 'apps.json';
const PID_DIR = '/data/storage/el2/base/cache/harbor/';

function exists(p: string): boolean {
  try {
    return fileIo.accessSync(p);
  } catch (e) {
    return false;
  }
}
function readText(p: string): string {
  try {
    return fileIo.readTextSync(p);
  } catch (e) {
    return '';
  }
}
function writeText(p: string, text: string): void {
  try {
    const f = fileIo.openSync(p, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(f.fd, text);
    } finally {
      fileIo.closeSync(f);
    }
  } catch (e) {
    // 宿主 .config 偶发不可写；调用方按「无状态」继续
  }
}
function ensureDir(p: string): void {
  try {
    if (!exists(p)) fileIo.mkdirSync(p);
  } catch (e) {
  }
}
function listDir(p: string): string[] {
  try {
    return fileIo.listFileSync(p);
  } catch (e) {
    return [];
  }
}
function stripSuffix(name: string, suffix: string): string {
  return name.endsWith(suffix) ? name.substring(0, name.length - suffix.length) : name;
}
function pidfileFor(name: string): string {
  return PID_DIR + name + '.pid';
}

function loadState(): HarborState {
  const text = readText(STATE_PATH);
  if (!text) return {} as HarborState;
  try {
    return JSON.parse(text) as HarborState;
  } catch (e) {
    return {} as HarborState;
  }
}
function loadSettings(): HarborSettings {
  const text = readText(SETTINGS_PATH);
  if (!text) return {} as HarborSettings;
  try {
    return JSON.parse(text) as HarborSettings;
  } catch (e) {
    return {} as HarborSettings;
  }
}
export function saveSettings(s: HarborSettings): void {
  ensureDir(HARBOR_DIR);
  writeText(SETTINGS_PATH, JSON.stringify(s));
}

// 扫描 brew opt 与手工 unit；unit 文件存在即为有效服务。
function discoverUnits(): AppEntry[] {
  const out: AppEntry[] = [];
  const seen: string[] = [];
  for (const formula of listDir(BREW_OPT)) {
    const dir = BREW_OPT + formula + '/';
    for (const file of listDir(dir)) {
      if (!file.startsWith('sh.brew.') || !file.endsWith('.service')) continue;
      if (seen.includes(formula)) break;
      seen.push(formula);
      out.push({ name: formula, type: 'unit', unit: dir + file, pidfile: pidfileFor(formula) });
      break;
    }
  }
  for (const file of listDir(MANUAL_UNITS)) {
    if (!file.endsWith('.service')) continue;
    const name = stripSuffix(file, '.service');
    if (seen.includes(name)) continue;
    seen.push(name);
    out.push({ name: name, type: 'unit', unit: MANUAL_UNITS + file, pidfile: pidfileFor(name) });
  }
  return out;
}

function discoverExec(): AppEntry[] {
  const out: AppEntry[] = [];
  for (const file of listDir(EXEC_DIR)) {
    if (!file.endsWith('.json')) continue;
    const text = readText(EXEC_DIR + file);
    if (!text) continue;
    try {
      const e = JSON.parse(text) as ExecEntry;
      if (!e.name || !e.bin) continue;
      out.push({
        name: e.name,
        type: 'exec',
        bin: e.bin,
        args: e.args ?? [],
        log: e.log ?? '',
        env: e.env ?? ({} as Record<string, string>),
        pidfile: pidfileFor(e.name)
      });
    } catch (err) {
    }
  }
  return out;
}

// 一次性迁移旧 apps.json：exec 条目拆到 exec.d，其余状态写入 state/settings。
function migrateLegacy(): void {
  if (!exists(LEGACY_PATH)) return;
  const text = readText(LEGACY_PATH);
  let cfg: AppsConfig | undefined = undefined;
  if (text) {
    try {
      cfg = JSON.parse(text) as AppsConfig;
    } catch (e) {
      cfg = undefined;
    }
  }
  if (cfg !== undefined) {
    ensureDir(HARBOR_DIR);
    ensureDir(EXEC_DIR);
    const state: HarborState = loadState();
    const disabled: string[] = state.disabled ?? [];
    const timers: Record<string, TimerSpec> = state.timers ?? ({} as Record<string, TimerSpec>);
    for (const a of cfg.apps ?? []) {
      if (a.type !== 'unit' && a.bin) {
        const e: ExecEntry = {
          name: a.name,
          bin: a.bin,
          args: a.args ?? [],
          log: a.log ?? '',
          env: a.env ?? ({} as Record<string, string>)
        };
        writeText(EXEC_DIR + a.name + '.json', JSON.stringify(e));
      }
      if (a.enabled === false && !disabled.includes(a.name)) disabled.push(a.name);
      if (a.timer) timers[a.name] = a.timer;
    }
    writeText(STATE_PATH, JSON.stringify({ disabled: disabled, timers: timers } as HarborState));
    saveSettings({ autoHideOnLaunch: cfg.autoHideOnLaunch === true });
  }
  try {
    fileIo.renameSync(LEGACY_PATH, LEGACY_PATH + '.migrated');
  } catch (e) {
  }
}

// 读取有效服务清单：扫描结果 + 用户状态叠加。
export function loadApps(): AppsConfig {
  migrateLegacy();
  const state = loadState();
  const settings = loadSettings();
  const disabled: string[] = state.disabled ?? [];
  const timers: Record<string, TimerSpec> = state.timers ?? ({} as Record<string, TimerSpec>);
  const apps: AppEntry[] = discoverUnits().concat(discoverExec());
  for (const app of apps) {
    app.enabled = !disabled.includes(app.name);
    const timer = timers[app.name];
    if (timer) app.timer = timer;
  }
  return { apps: apps, autoHideOnLaunch: settings.autoHideOnLaunch === true };
}

// 保存用户状态（不保存服务本身：unit 由磁盘发现，exec 各自一个文件）。
export function saveApps(cfg: AppsConfig): void {
  ensureDir(HARBOR_DIR);
  ensureDir(EXEC_DIR);
  const disabled: string[] = [];
  const timers: Record<string, TimerSpec> = {} as Record<string, TimerSpec>;
  for (const app of cfg.apps) {
    if (app.enabled === false) disabled.push(app.name);
    if (app.timer) timers[app.name] = app.timer;
  }
  writeText(STATE_PATH, JSON.stringify({ disabled: disabled, timers: timers } as HarborState));
  saveSettings({ autoHideOnLaunch: cfg.autoHideOnLaunch === true });
}

export function writeExecEntry(name: string, bin: string, args: string[], log: string): void {
  ensureDir(EXEC_DIR);
  const e: ExecEntry = { name: name, bin: bin, args: args, log: log };
  writeText(EXEC_DIR + name + '.json', JSON.stringify(e));
}

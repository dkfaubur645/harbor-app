// brew 服务失效判据（单一来源，供 IpcServer 与 Index 共用）
// 服务清单现在完全来自磁盘发现，失效的 unit 不会进入清单；
// 这里保留判据与 cleanup 兼容入口，供旧版 CLI / UI 调用。
import fileIo from '@ohos.file.fs';
import { loadApps, saveApps, AppsConfig, AppEntry } from './Config';

const BREW_OPT = '/storage/Users/currentUser/.harmonybrew/opt/';

export interface CleanupResult {
  disabled: string[];
  removed: string[];
  error: string;
}

export function isBrewUnit(unit: string): boolean {
  return unit.startsWith(BREW_OPT) && unit.endsWith('.service');
}

// brew unit 文件是否已从磁盘消失（formula 已卸载）
export function brewUnitMissing(unit: string): boolean {
  if (!isBrewUnit(unit)) return false;
  try {
    return !fileIo.accessSync(unit);
  } catch (e) {
    return true;  // 读不到视为失效，与 CLI 的 os.path.exists=False 对齐
  }
}

// 兼容 `harbor cleanup`：磁盘发现模型下失效条目已不存在，
// 这里只处理残留在 state.json 中的用户状态（禁用/定时器）。
export function cleanupBrewApps(name: string, prune: boolean): CleanupResult {
  const result: CleanupResult = { disabled: [], removed: [], error: '' };
  try {
    const cfg: AppsConfig = loadApps();
    const targets: AppEntry[] = cfg.apps.filter((a: AppEntry) =>
      (name.length === 0 || a.name === name) &&
      a.type === 'unit' && a.unit !== undefined && brewUnitMissing(a.unit));
    if (targets.length === 0) return result;
    const names: string[] = targets.map((a: AppEntry) => a.name);
    if (prune) {
      result.removed = names;
    } else {
      for (const a of targets) {
        if (a.enabled !== false) {
          a.enabled = false;
          result.disabled.push(a.name);
        }
      }
      if (result.disabled.length === 0) return result;
    }
    saveApps(cfg);
  } catch (e) {
    result.error = JSON.stringify(e);
  }
  return result;
}

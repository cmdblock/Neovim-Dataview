/**
 * file 子对象辅助：Page JSON 的 `file` → 运行时文件视图。
 *
 * 遵循 Obsidian/Dataview 约定（协议 §3）：
 * - `name/path/folder/ext/size/tags/links` 原样保留（拷贝）；
 * - `ctime/mtime`（Unix 秒）转 luxon DateTime（序列化时回 DateVal）；
 * - `tasks` 经 tasks.js 打内部标记（序列化 → TaskVal）；
 * - 缺失字段补默认值（§3 规则 5：不存在的属性不报错）。
 *
 * 路径一律字符串处理（Vault 相对路径 + 正斜杠），不使用 path.join。
 *
 * @module dataview/file
 */

import { ingestTasks } from "./tasks.js";

/**
 * @param {any} raw 原始 file 对象（可缺省）
 * @param {string} pageId 页面 id（兜底路径）
 * @param {any} lux luxon 适配层
 * @returns {any} 文件视图
 */
export function buildFileView(raw, pageId, lux) {
  const src = raw && typeof raw === "object" && !Array.isArray(raw) ? raw : {};
  const str = (v, dflt) => (typeof v === "string" ? v : dflt);
  const num = (v, dflt) => (typeof v === "number" && Number.isFinite(v) ? v : dflt);

  const path = str(src.path, typeof pageId === "string" ? pageId : "");
  const file = {
    name: str(src.name, ""),
    path,
    folder: str(src.folder, ""),
    ext: str(src.ext, ""),
    size: num(src.size, 0),
    ctime: unixSecondsToDateTime(num(src.ctime, 0), lux),
    mtime: unixSecondsToDateTime(num(src.mtime, 0), lux),
    tags: Array.isArray(src.tags) ? src.tags.slice() : [],
    links: Array.isArray(src.links) ? src.links.slice() : [],
    tasks: ingestTasks(src.tasks, path),
  };
  return file;
}

/**
 * Unix 秒 → luxon DateTime（两模式均支持 fromJSDate；fallback 子集亦含）。
 * @param {number} seconds
 * @param {any} lux
 * @returns {any}
 */
function unixSecondsToDateTime(seconds, lux) {
  return lux.DateTime.fromJSDate(new Date(seconds * 1000));
}

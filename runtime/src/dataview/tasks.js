/**
 * 任务对象：Page JSON `file.tasks` → 运行时任务视图。
 *
 * - 拷贝字段并规范化类型（text 字符串、completed 布尔、line 整数或 null）；
 * - 打 `TASK_MARK`（序列化 → TaskVal，见 utils/serialize.js）；
 * - 挂非枚举 `path`（任务所在页面的 Vault 相对路径），供 TaskVal.path 使用；
 *   非枚举保证不改变 JSON 展示与 stableKey/distinct 的键集。
 *
 * @module dataview/tasks
 */

/** 任务视图内部标记（非枚举 Symbol）。 */
export const TASK_MARK = Symbol.for("nvim-dataview.task");

/**
 * @param {any} raw 原始任务数组（可缺省）
 * @param {string} pagePath 任务所属页面路径
 * @returns {any[]} 任务视图数组
 */
export function ingestTasks(raw, pagePath) {
  if (!Array.isArray(raw)) return [];
  return raw
    .filter((t) => t && typeof t === "object" && !Array.isArray(t))
    .map((t) => {
      const task = {
        text: typeof t.text === "string" ? t.text : String(t.text ?? ""),
        completed: !!t.completed,
        line: Number.isInteger(t.line) ? t.line : null,
        section: typeof t.section === "string" ? t.section : "",
      };
      Object.defineProperty(task, TASK_MARK, { value: true, enumerable: false });
      Object.defineProperty(task, "path", {
        value: typeof pagePath === "string" && pagePath ? pagePath : null,
        enumerable: false,
        writable: true,
        configurable: true,
      });
      return task;
    });
}

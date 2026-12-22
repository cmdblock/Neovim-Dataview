/**
 * 测试 fixtures：与 docs/protocol.md §3 一致的内存 pages。
 *
 * 覆盖点：中文字段/标签、date/duration 标记、嵌套字段、根目录页（folder:""）、
 * 任务（含已完成）、多文件夹（前缀匹配用）。
 *
 * @module tests/fixtures
 */

/**
 * 构造 4 个页面：
 * - `10-Work/math.md`    tags:[数学,学习]  status:todo due:2026-11-13  1 个未完成任务
 * - `10-Work/english.md` tags:[学习]       status:todo due:2026-11-20  span:P3D
 * - `index.md`           tags:[todo]       status:done 嵌套 date 1 个已完成任务
 * - `20-Home/生活.md`     tags:[生活]       status:todo due:2026-12-01
 * @returns {any[]}
 */
export function makePages() {
  return [
    {
      id: "10-Work/math.md",
      file: {
        name: "math",
        path: "10-Work/math.md",
        folder: "10-Work",
        ext: "md",
        size: 1024,
        ctime: 1790000000,
        mtime: 1791000000,
        tags: ["数学", "学习"],
        links: ["other-note"],
        tasks: [{ text: "写总结", completed: false, line: 12, section: "## 任务" }],
      },
      fields: { status: "todo", priority: 3, due: { type: "date", value: "2026-11-13" }, title: "数学笔记" },
    },
    {
      id: "10-Work/english.md",
      file: {
        name: "english",
        path: "10-Work/english.md",
        folder: "10-Work",
        ext: "md",
        size: 2048,
        ctime: 1790000200,
        mtime: 1791000200,
        tags: ["学习"],
        links: ["math"],
        tasks: [],
      },
      fields: {
        status: "todo",
        due: { type: "date", value: "2026-11-20" },
        span: { type: "duration", value: "P3D" },
        title: "英语笔记",
      },
    },
    {
      id: "index.md",
      file: {
        name: "index",
        path: "index.md",
        folder: "",
        ext: "md",
        size: 512,
        ctime: 1790000100,
        mtime: 1791000100,
        tags: ["todo"],
        links: [],
        tasks: [{ text: "已完成任务", completed: true, line: 3, section: "" }],
      },
      fields: {
        status: "done",
        nested: { deep: { when: { type: "date", value: "2026-01-02T03:04:05" } }, list: [1, 2] },
      },
    },
    {
      id: "20-Home/生活.md",
      file: {
        name: "生活",
        path: "20-Home/生活.md",
        folder: "20-Home",
        ext: "md",
        size: 256,
        ctime: 1790000300,
        mtime: 1791000300,
        tags: ["生活"],
        links: [],
        tasks: [],
      },
      fields: { status: "todo", due: { type: "date", value: "2026-12-01" }, title: "生活笔记" },
    },
  ];
}

/**
 * 当前页 fixture（= math 页，含未完成任务）。
 * @returns {any}
 */
export function makeCurrent() {
  return makePages()[0];
}

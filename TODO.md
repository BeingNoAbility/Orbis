# Orbis TODO & Roadmap

本文档用于追踪 Orbis 后续计划推进的功能增强与细节打磨项（面向 `v3.0.x` 维护与后续迭代）。

---

## 文件管理器主业

- [ ] **桌面端原生拖拽交互**：支持从系统文件管理器拖入文件/文件夹上传，以及应用内列表拖进子目录和双栏分屏间拖拽传输。
- [ ] **更多压缩归档格式在线预览**：在 ZIP / CBZ 基础上调研扩展 7z / RAR / CBR 在线目录浏览与解压支持。
- [ ] **桌面端 PDF 初始缩放比例优化**：宽屏桌面打开 PDF 时默认采用更舒适的整页/适中阅读倍率。

## 多端体验与外部联动

- [ ] **Android 记住默认外部播放器**：允许用户在 Android 设置页选择并记住常用外部播放器包名（如 Nova / MX Player / mpvKt / VLC），一键直达并提升 `ActivityResult` 进度回传兼容性。
- [ ] **Android TV「继续观看」卡片视觉升级**：为继续观看条目补齐海报缩略图与右侧渐隐遮罩，与下方 6 列海报墙视觉保持一致。
- [ ] **手机横屏自适应导航栏**：在手机横屏小高度场景下将底部 `NavigationBar` 切换为紧凑侧边 `NavigationRail`，释放更多网格浏览空间。
- [ ] **移动端海报网格单点更多入口**：在手机海报网格卡片提供显式「更多（`⋮`）」操作按钮，降低长按发现门槛。

## 无障碍持续完善（WCAG 2.1 AA 进阶）

- [ ] **`OrbisFrostedMenu` 完整键盘支持**：补齐 `FocusScope` 初始聚焦、上下方向键遍历、`Esc` 关闭以及 `checked` / `selected` 读屏语义。
- [ ] **2.0× 系统字体缩放全面自适应**：将剩余固定高度栏位（顶栏、面包屑、桌面 Tab/工具栏/状态栏、TV Hero 横幅、EPUB 目录项等）统一改为 `minHeight` 自适应布局，并保留 Android 14+ 非线性字体缩放曲线。
- [ ] **触控热区全面 ≥ 48×48dp**：提升移动端与触控平板的次级操作区（紧凑播放胶囊、面包屑芯片、桌面复用组件）至 48dp 标准。
- [ ] **剩余细节对比度与键盘可达性**：校准 `ThemeData.focusColor`、EPUB 主题配色与 `PlayerTopChip(accent: true)` 对比度；为桌面文件列表补充方向键导航、`Shift+F10` 上下文菜单与侧边栏站点键盘菜单入口。
- [ ] **强化真实组件级无障碍回归测试**：在 `test/accessibility_wcag_test.dart` 中对 `MobileShell`、`DesktopShell`、`TransfersPanel` 与设置页在 `2.0x textScaler` 下启用完整 `androidTapTargetGuideline` 与 `textContrastGuideline` 检查。

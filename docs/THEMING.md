# 主题开发规范

## 主题系统长什么样

一个主题就是一个 `AppPalette`，定义在 `app/lib/ui/themes.dart`，包含 **11 个颜色**和一个亮度标记。

| 字段 | 用途 |
| --- | --- |
| `background` | 页面底色 |
| `backgroundAlt` | 比底色更沉的一层，用于分层背景 |
| `surface` | 卡片、播放条、弹层的表面色 |
| `foreground` | 正文文字与图标 |
| `foregroundMuted` | 次要文字（时间、计数、说明） |
| `primary` | 强调色：选中态、播放键、进度条 |
| `error` | 失败态 |
| `success` | 成功态 |
| `warning` | 警告态 |
| `dark` | `true` 为深色主题，决定 `Brightness` |
| `id` / `name` | 见下 |

调色板通过 `buildThemeFromPalette()` 转成 `ColorScheme`，界面组件只允许读 `Theme.of(context).colorScheme`，不允许自己写死颜色。

## 硬性规则

1. **不许在组件里硬编码颜色。** 需要新颜色时，先判断它属于上面 11 个语义中的哪一个；确实不属于，才考虑扩展 `AppPalette`（那属于接口变更，要单独提 PR 并更新本文）。
2. **`id` 是持久化键，一旦发布不可更改。** 用户的选择存在设置里，改 `id` 等于让所有老用户掉回默认主题。格式：小写 kebab-case，例如 `rose-pine`。
3. **`name` 面向用户**，中文名 + 英文原名，例：`Rosé Pine`、`Midnight（默认）`。
4. **对比度**：`foreground` 对 `background` 不低于 7:1（正文）；`foregroundMuted` 对 `background` 不低于 4.5:1。播放条和卡片上有半透明叠加，实际对比度会更低，按更严的标准取色。
5. **`primary` 不要选通用的系统蓝。** 蓝色会和专辑封面抢视觉，也会让界面看起来像系统默认控件。现有主题的强调色都是暖色或特色色，请保持这个取向。
6. **深色主题的 `background` 不要用纯黑**（`#000000`）。纯黑在 OLED 上会让界面元素边界消失，滚动时出现拖影。现有最深的取值在 13–18 之间。
7. **浅色主题必须真测**。`catppuccin-latte` 是目前唯一的浅色主题，加浅色主题时尤其注意：封面阴影、播放条的毛玻璃、进度条底色在浅色下容易看不见。

## 新增一个主题

1. 在 `app/lib/ui/themes.dart` 的 `appPalettes` 列表末尾追加一个 `AppPalette`，11 个颜色全部填。
2. 跑 `flutter analyze`，确认无误。
3. 在设置页的主题列表里确认能选中并立即生效（设置 → 主题配色）。
4. 逐项检查下面这张清单。

## 验收清单

新主题必须在这些位置都看过，缺一项不算完成：

- [ ] 首页：四张主入口卡（饱和渐变上的白字是否清楚）
- [ ] 首页：漫游四张小卡
- [ ] 首页：推荐歌单的无封面状态（黑胶占位，彩色标签由歌名哈希得出）
- [ ] 列表页：歌名、歌手、时长三行文字层级
- [ ] 播放条：毛玻璃表面上的歌名与时间
- [ ] 全屏播放页：大封面背后的背景色
- [ ] 歌词页：当前行高亮与非当前行
- [ ] 车载模式：近黑底上的白字（车载模式固定深色，不受主题影响，但要确认从主题切换进去没有突兀感）
- [ ] 弹层：菜单、队列、歌单选择的表面与分割线
- [ ] 浅色主题额外确认：阴影可见、播放条不透明到能读清文字

## 现有主题

| id | 名称 |
| --- | --- |
| `midnight` | Midnight（默认） |
| `catppuccin-mocha` | Catppuccin Mocha |
| `tokyo-night` | Tokyo Night |
| `dracula` | Dracula |
| `nord` | Nord |
| `gruvbox-dark` | Gruvbox |
| `rose-pine` | Rosé Pine |
| `everforest-dark` | Everforest |
| `monokai` | Monokai |
| `solarized-dark` | Solarized |
| `one-dark` | One Dark |
| `catppuccin-latte` | Catppuccin Latte |

大多取自成熟的开源配色方案，便于用户在自己的编辑器与播放器之间保持一致的观感。

## 跟随封面变色

播放时会从专辑封面提取主色作为强调色，并做亮度与饱和度校正，避免取到过暗或过灰的颜色。这条逻辑与调色板独立，新主题不需要额外处理，但要注意：如果主题的 `primary` 与封面主色非常接近，强调元素会失去辨识度，验收时请用一张彩色封面和一张灰度封面各试一次。

# Share Poster Card (`discourse-share-poster`)

纯前端的 Discourse 主题组件（Theme Component），可将任意帖子一键生成为带底部二维码的高清分享海报，并深度对接 Discourse 原生邀请机制（`POST /invites.json`），实现：

> **扫码 → 填邮箱 → 点邮件激活 → 跨微信 / 邮件 App / 浏览器稳稳直接落地回原帖**

---

## 核心特性

- **纯前端架构（Zero Backend, Zero Rebuild）**：仅包含标准 Discourse Theme Component 文件，无需修改后端 Ruby 代码，无需重建 Docker 容器。
- **现代 Glimmer 兼容性**：兼容 Discourse `3.4+` 及 `2026.12.0-latest`，采用官方 Glimmer 帖子菜单扩展 API `api.registerValueTransformer("post-menu-buttons", ...)` 与 `<DModal>`。
- **零外部 CDN / 零跨域污染**：
  - 内置纯 JS 二维码算法库 [`javascripts/lib/qrcode-min.js`](./javascripts/lib/qrcode-min.js)（ISO/IEC 18004 Model 2，完整支持 v1–v40、UTF-8 编码、L/M/Q/H 容错、BCH 格式/版本校验与 8 掩码最优惩罚评估），无任何外链 JS 或外部二维码 API。
  - 原生 HTML5 `<canvas>` 2D API 2x 高清绘制（逻辑宽 `750px`，物理宽 `1500px`，高度随内容自适应），避免截图库与跨域图片导致的画布污染。
- **双轨分流 + 本地缓存 + 优雅降级**：
  - 有邀请权限用户自动调用 `POST /invites.json` 绑定 `topic_id` 创建专属邀请链接，并按 `share_invite_${userId}_${topicId}` 缓存在 `localStorage` 中避免重复生成。
  - 接口 403 / 异常 / 无权限 / 匿名访客静默降级到 `fallback_invite_url` 或原帖直达链接，永不报错卡死。
- **扫码友好设计**：二维码使用容错级别 `M`，整数物理像素对齐绘制，四周保留至少 `4` 个模块宽度的纯白静区（Quiet Zone），在微信内缩略图下仍可秒扫。
- **双入口显式动作按钮（「分享到微信」）**：
  - **话题底部主动作栏**：通过 `api.registerTopicFooterButton` 在原生 `[分享]` 大按钮旁注入微信绿色图标 `[分享到微信]` 按钮，默认生成 1 楼主帖海报（长帖未加载 1 楼时自动请求 `/t/:id/1.json`）。
  - **每楼帖子操作栏**：通过 `api.registerValueTransformer("post-menu-buttons", ...)` 与 `buttonLabels.show()` 显示带文字的 `[分享到微信]` 按钮，支持按楼层独立生成分享海报。
  - **内置微信图标兜底**：自动检测并注入 `#fab-weixin` SVG `<symbol>`，无需重建站点图标缓存即可立即正常显示。
- **一键导出**：弹窗预览使用 `<img>` 渲染（原生支持微信 / iOS 长按保存与转发），提供 **复制图片**（`ClipboardItem`，桌面微信直接 `Ctrl+V` 粘贴）与 **下载 PNG**（`post-${topic_id}-${post_number}.png`）。

---

## 工作原理

```text
点击话题底部「分享到微信」或帖子右下角「分享到微信」按钮
  │
  ▼
检查 currentUser && (admin || staff || can_invite_to_forum)
  ├─ 情况 A（有邀请权限）
  │    ├─ 查 localStorage["share_invite_<userId>_<topicId>"]
  │    │    ├─ 命中且未过期 → 直接复用（isPersonalInvite = true）
  │    │    └─ 未命中/已过期 → POST /invites.json（带 topic_id、max_redemptions_allowed、expires_at）
  │    │         ├─ 成功 → 写入缓存并绘制专属邀请码（isPersonalInvite = true）
  │    │         └─ 403/网络异常 → 静默降级到情况 B
  └─ 情况 B（无权限 / 未登录 / 接口降级）
       ├─ 若后台配置了 fallback_invite_url → 使用通用邀请链接
       └─ 否则 → 使用 ${origin}/t/${topic_id}/${post_number}
```

---

## 目录结构

```text
discourse-share-poster/
├── about.json
├── settings.yml
├── common/
│   └── common.scss
├── javascripts/
│   ├── lib/
│   │   └── qrcode-min.js
│   └── discourse/
│       └── api-initializers/
│           └── share-poster.gjs
├── README.md
└── LICENSE
```

---

## 安装步骤

1. 登录 Discourse 管理后台：**Admin → Appearance（外观）→ Themes & Components（主题与组件）→ Components（组件）**。
2. 点击 **Install（安装）→ From a Git repository（从 Git 仓库）**。
3. 输入仓库地址：
   ```text
   https://github.com/arthurshawcn/discourse-share-poster
   ```
4. 安装完成后，在组件详情页将 **Include component on these themes（应用到以下主题）** 勾选你当前启用的主题。
5. （可选）如需让高信任等级老用户也自动生成专属邀请码，可在后台 **Settings → Users → `invite allowed groups`** 中添加对应用户组。

---

## 后台配置项（`settings.yml`）

| 配置项 | 类型 | 默认值 | 说明 |
| :--- | :--- | :--- | :--- |
| `action_button_text` | `string` | `"分享到微信"` | 帖子操作栏与话题底部显示的分享动作按钮文案。 |
| `show_in_topic_footer` | `bool` | `true` | 是否在话题最底部的『分享』大按钮旁显示『分享到微信』动作按钮。 |
| `show_in_post_menu` | `bool` | `true` | 是否在每一楼帖子右下角操作栏显示『分享到微信』图文动作按钮。 |
| `fallback_invite_url` | `string` | `""` | 无权限创建动态邀请或接口失败时的兜底通用邀请链接（如 `https://domain.com/invites/xxxx`）。留空则降级为原帖直达链接。 |
| `invite_max_uses` | `integer` | `15` | 动态创建的专属邀请链接最大使用次数（防滥发）。若站点自身限制更严格，会自动取较小值。 |
| `invite_expire_days` | `integer` | `30` | 动态创建的专属邀请链接有效天数。 |
| `footer_tip_text` | `string` | `"长按扫码 · 受邀加入完整讨论"` | 海报底部主引导文案。 |
| `footer_sub_text` | `string` | `"填写邮箱即可注册（未收到请查垃圾箱）"` | 海报底部副提示文案。 |
| `show_inviter_watermark` | `bool` | `true` | 使用专属邀请链接时，是否在海报底部显示「由 @用户名 邀请加入」。 |
| `brand_accent_color` | `string` | `"#1a2b4c"` | 海报顶部 8px 装饰条与站点标题强调色（十六进制色值）。 |
| `max_excerpt_length` | `integer` | `240` | 海报正文摘要截取的最大字符数（自动过滤噪声元素并折叠空白）。 |

---

## 效果预览

> 截图占位：安装后可在下方替换为真实海报与弹窗截图。
>
> - `[ ]` 话题底部 `[分享]` 旁与帖子操作栏「分享到微信」双入口预览
> - `[ ]` 海报预览弹窗（含专属邀请直达码 & 邀请人水印）
> - `[ ]` 微信长按扫码落地原帖流程截图

---

## 兼容性与说明

- **Discourse 版本**：`3.4.0+` 及 `2026.12.0-latest`。
- **跳过场景**：自动隐藏于私信（PM）、已删除帖子、小动作帖（`post_type === 3`）及悄悄话（`post_type === 4`）。
- **剪贴板提示**：部分移动端浏览器或非 HTTPS 环境不支持 `navigator.clipboard.write([new ClipboardItem(...)])`，此时组件会自动提示用户点击「下载 PNG」或长按保存。

---

## License

[MIT License](./LICENSE) © 2026 Arthur Shaw

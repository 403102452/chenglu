# 澄路管理后台视觉与前端开发规范（Admin UI Spec）

> 适用范围：`dist/admin.html`（管理后台）及共享工作台组件（`dist/account.html`、`dist/portal.css`、`dist/portal.js` 及所有 `*-ui.js` 扩展模块）。
> 核心原则：**承接澄路官网黑、白、蓝视觉基因，面向高频运营场景收口为高信息密度、低视觉噪音、强语义反馈的控制台体系。**
> 后续所有新增页面、面板、表格、弹窗与表单，**必须直接复用本规范的 Design Tokens 与组件类名，禁止散落硬编码色值、内联样式或 `!important` 覆盖。**

---

## 1. 设计原则

1. **中性骨架，精准用色**：画布、卡片、边框、表头全部使用冷中性灰阶（Slate/Gray），仅将品牌蓝（`#2563EB`）用于主操作、当前导航态与焦点轮廓，避免大面积泛蓝边框造成视觉疲劳。
2. **语义色独立于品牌色**：成功用翠绿、警告/待处理用琥珀、异常/危险用深红、进行中/信息用品牌蓝、归档/关闭用中性灰，禁止用品牌蓝替代成功状态。
3. **数据优先与左对齐阅读流**：所有页面、表单、卡片（含登录页）统一采用左对齐阅读流；金额、指标、单号、时间戳统一开启 `font-variant-numeric: tabular-nums`，确保纵向扫视严格对齐。
4. **字号与对比度底线**：正文与表格不低于 `13px`，次级标签与时间戳不低于 `12px`（禁止出现 `10px`、`11px` 蚂蚁字）；所有正文与辅助文案对比度须满足 WCAG AA（≥ 4.5:1）。
5. **克制圆角与层级**：取消大圆角浮雕和花哨动效；结构层级靠 `1px` 中性灰边框与微弱冷灰画布差建立，不使用无意义的卡片悬停跳动动画。

---

## 2. Design Tokens（CSS 变量规范）

所有工作台样式均在 `dist/portal.css` 中通过 `:root` / `body[data-portal]` 定义，后续开发严禁绕过变量硬编码颜色或圆角。

### 2.1 色彩系统

| 类别 | Token 名称 | 色值 | 用途说明 |
| :--- | :--- | :--- | :--- |
| **画布与表面** | `--p-bg` | `#F6F7F9` | 工作台主画布底色 |
| | `--p-surface` | `#FFFFFF` | 面板、指标卡、弹窗、表单控件底色 |
| | `--p-subtle` | `#F1F3F6` | 侧栏底色、表头底色、次级信息块底色 |
| | `--p-hover` | `#EAEEF4` | 列表行、导航项、次级按钮悬停底色 |
| **结构边框** | `--p-border` | `#E2E6EE` | 卡片、表格、分割线默认边框 |
| | `--p-border-strong` | `#CBD2DF` | 输入框默认边框、次级按钮边框 |
| **文字层级** | `--p-text` | `#0F172A` | 主标题、关键数据、正文主色 |
| | `--p-text-secondary` | `#475569` | 表单标签、次级正文、导航默认文字 |
| | `--p-text-muted` | `#64748B` | 提示说明、时间戳、表头文字、空状态 |
| **品牌主色** | `--p-brand` | `#2563EB` | 主按钮、选中态竖条、焦点环、链接 |
| | `--p-brand-hover` | `#1D4ED8` | 主按钮与链接悬停态 |
| | `--p-brand-soft` | `#EFF4FF` | 导航激活底色、信息提示底色 |
| | `--p-brand-border` | `#BFDBFE` | 信息提示边框、选中块边框 |
| **语义：成功** | `--p-success-text` | `#047857` | 已收款、已交付、已完成、可用库存、已入账 |
| | `--p-success-bg` | `#ECFDF5` | 成功徽章背景 |
| | `--p-success-border` | `#A7F3D0` | 成功徽章边框 |
| **语义：警告** | `--p-warn-text` | `#B45309` | 待确认、待付款、核实中、退款审核中、待回复、到期提醒 |
| | `--p-warn-bg` | `#FFFBEB` | 警告徽章与紧急待办背景 |
| | `--p-warn-border` | `#FDE68A` | 警告徽章边框 |
| **语义：危险** | `--p-danger-text` | `#B91C1C` | 失败、已退回、已回收、危险按钮文字、表单错误 |
| | `--p-danger-bg` | `#FEF2F2` | 危险徽章与危险按钮悬停背景 |
| | `--p-danger-border` | `#FECACA` | 危险徽章与危险按钮边框 |
| **语义：中性** | `--p-neutral-text` | `#475569` | 已取消、已退款、已关闭、已停用 |
| | `--p-neutral-bg` | `#F1F5F9` | 中性徽章背景 |
| | `--p-neutral-border` | `#E2E8F0` | 中性徽章边框 |

### 2.2 圆角、阴影与间距阶梯

| 维度 | Token 名称 | 值 | 适用元素 |
| :--- | :--- | :--- | :--- |
| **圆角** | `--p-radius-lg` | `10px` | `.panel`、`.metric`、`.auth-box`、`dialog` |
| | `--p-radius-md` | `8px` | `.portal-button`、`input` / `select` / `textarea`、`.side-nav button`、`.info-banner`、`.attention-item` |
| | `--p-radius-sm` | `6px` | `.status` 徽章、小型内联标签 |
| **阴影** | `--p-shadow-sm` | `0 1px 2px rgba(15, 23, 42, 0.04)` | 面板、指标卡、次级按钮 |
| | `--p-shadow-md` | `0 10px 30px rgba(15, 23, 42, 0.08)` | 登录卡片 `.auth-box`、悬浮提示 `#toast` |
| | `--p-shadow-lg` | `0 24px 64px rgba(15, 23, 42, 0.16)` | 模态弹窗 `dialog` |
| **布局尺寸** | `--p-sidebar-w` | `236px`（`≤1100px` 收窄为 `204px`） | 左侧工作台导航 |
| | `--p-topbar-h` | `64px` | 右侧工作区粘性顶栏 |
| | `--p-content-max` | `1240px` | 右侧工作区最大内容宽度 |

---

## 3. 排版规范

- **字体族**：
  - 主字体：`--p-font-sans: -apple-system, BlinkMacSystemFont, "PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", "Segoe UI", sans-serif;`
  - 等宽字体：`--p-font-mono: "SFMono-Regular", ui-monospace, Menlo, Consolas, monospace;`
- **字阶规范**：

| 层级 | 选择器 | 字号 / 行高 | 字重 | 补充规则 |
| :--- | :--- | :--- | :--- | :--- |
| 工作区主标题 | `.portal-topbar h1` | `20px` / `1.35` | `600` | 字距 `-0.02em` |
| 面板主标题 | `.panel h2` | `16px` / `1.4` | `600` | 字距 `-0.015em` |
| 面板副标题 | `.panel-subtitle` | `13px` / `1.65` | `400` | 颜色 `--p-text-muted` |
| 指标数值 | `.metric b` / `.amount` | `26px` / `1.2` | `650` | `font-variant-numeric: tabular-nums` |
| 正文与表单输入 | `body` / `.field input` | `14px` / `1.6` | `400` | 文本域行高 `1.7` |
| 表格单元格 | `.portal-table td` | `13.5px` / `1.55` | `400` | 金额/时间单元格等宽数字 |
| 表头与数据标签 | `.portal-table th` / `.data-label` | `12px` / `1.4` | `600` | 颜色 `--p-text-muted` |
| 辅助提示与徽章 | `.field small` / `.status` / `td small` | `12px` / `1.5` | `400` / `550` | 严禁低于 `12px` |

---

## 4. 布局与响应式规范

### 4.1 桌面端双栏工作台（`> 760px`）
- 整体结构：`header.site-header`（顶部主站栏，高度 `72px`）下方为 `.portal-layout`，占满剩余视口高度 `calc(100dvh - var(--header-height))`。
- 左侧 `.sidebar`：固定宽度 `236px`，内部纵向 flex，`.side-nav` 独立滚动，`.sidebar-foot` 固定贴底。
- 右侧 `.portal-main`：独立纵向滚动；顶部 `.portal-topbar` 吸顶（`position: sticky; top: 0`），带半透明磨砂底与 `1px` 底边；下方 `#workspace` 居中限宽 `1240px`。

### 4.2 移动端适配（`≤ 760px`）
- `.portal-layout` 切换为单栏自然流，取消内部双滚动容器。
- `.sidebar` 变为吸顶横向导航栏（`.side-nav` 横向滚动，不换行），底部辅助链接紧凑排列。
- `.metric-grid` 由 4 列转为 2 列；`.detail-grid` 与 `.product-admin-grid` 转为单列。
- 资金类宽表格统一添加 `.mobile-money` 类名，并在每个 `<td>` 上写明 `data-label="列名"`，移动端自动折叠为键值对卡片，杜绝整页横向溢出。

---

## 5. 标准组件规范

### 5.1 按钮（`.portal-button`）
| 类型 | 类名 | 视觉规范 | 适用场景 |
| :--- | :--- | :--- | :--- |
| **主按钮** | `.portal-button.primary` | 品牌蓝实底白字，高强调 | 每个表单或卡片区域**最多 1 个**核心主操作（如：保存、确认方案、核实到账） |
| **次级按钮** | `.portal-button` | 纯白底 + `--p-border-strong` 边框 + 深色文字 | 查看、刷新、导出、退回、返回列表 |
| **危险按钮** | `.portal-button.danger` | 白底 + `--p-danger-border` 边框 + `--p-danger-text` 文字，悬停浅红底 | 取消订单、回收权限、停用库存等不可逆/高风险操作 |

- 统一高度：桌面端 `min-height: 36px`（表单提交与登录主按钮 `42px`），移动端触控区不小于 `40px`。
- 禁用态：`opacity: 0.48; cursor: not-allowed;`。

### 5.2 状态徽章（`.status`）
所有状态必须通过统一语义类名呈现，新增状态时请将其归入以下 5 类之一：

- **成功态（绿）**：`.paid`, `.delivered`, `.completed`, `.ready`, `.credited`, `.active`
- **进行中 / 信息态（蓝）**：`.delivering`, `.replied`, `.assigned`
- **待处理 / 警告态（琥珀）**：`.pending_review`, `.quoted`, `.awaiting_payment`, `.payment_review`, `.refund_requested`, `.open`, `.pending`, `.mailbox_pending`, `.platform_pending`, `.registered_pending_subscription`
- **异常 / 危险态（红）**：`.failed`, `.rejected`, `.revoked`
- **中性 / 归档态（灰）**：`.cancelled`, `.refunded`, `.closed`, `.disabled`

### 5.3 面板（`.panel`）与指标卡（`.metric-grid` > `.metric`）
- 面板内边距统一 `22px 24px`（移动端 `18px`），面板间距 `20px`。
- 面板标题区统一使用 `.panel-heading`（左侧 `<h2>`，右侧操作按钮或更新时间），下方如有解释性文案使用 `.panel-subtitle`。
- 指标卡网格 `.metric-grid` 默认 4 列等宽（`repeat(4, minmax(0, 1fr))`），卡片内仅放 3 个层级：`<span>`（指标名）→ `<b>`（主数值）→ `<small>`（可选口径说明）。

### 5.4 数据表格（`.table-wrap` > `table.portal-table`）
- 所有表格必须包裹在 `.table-wrap` 中，防止极端窄屏撑破布局。
- 表头背景统一 `--p-subtle`，文字 `12px` 加粗 `--p-text-muted`，不换行。
- 数据行支持轻度悬停反馈（`tbody tr:hover` 背景 `#F8FAFC`），最后一行去底边。
- 单元格内允许主信息 + `<small>` 副信息（如订单号、邮箱），副信息字号固定 `12px`。

### 5.5 表单与筛选栏（`.form-grid`、`.field`、`.portal-filters`）
- 输入框、下拉框、文本域统一高度 `40px`（`textarea` 最小 `104px`），边框 `--p-border-strong`，聚焦时显示品牌蓝边框 + `3px` 淡蓝光晕（`0 0 0 3px rgba(37, 99, 235, 0.14)`）。
- 错误提示 `.form-error` 统一使用 `--p-danger-text`（红色），非空时自动显示，严禁用灰色弱化报错。
- 列表筛选栏 `.portal-filters` 采用横向 `flex` 排列，控件最小宽 `180px`，移动端自动纵向堆叠。

### 5.6 提示横幅（`.info-banner`）与待办列表（`.attention-item`）
- `.info-banner` 用于流程说明、风控提醒，采用 `--p-brand-soft` 底色 + `--p-brand-border` 边框 + 左侧 `3px` 品牌蓝强调线。
- `.attention-item` 用于今日待办与服务提醒，普通项用中性底色，紧急项（`.attention-urgent`）使用左侧 `3px` 琥珀强调线与极淡暖底，一眼区分优先级。

### 5.7 弹窗（`dialog#portal-modal`）
- 宽度 `min(580px, calc(100% - 32px))`，内边距 `24px 28px`，`border-radius: var(--p-radius-lg)`，背景遮罩 `rgba(15, 23, 42, 0.45)` + `blur(4px)`。
- 顶部 `.modal-top` 固定放模块标识 `.eyebrow` 与关闭按钮 `.close`。

---

## 6. 文案与交互规范

1. **角色隔离**：管理后台文案必须面向运营/管理员视角，严禁直接复用客户中心文案（例如登录页副标题、空状态指引）。
2. **明确动词**：按钮使用“动词 + 对象”或明确动作（如“核实到账”“填写交付内容”“保存设置”），避免模糊的“提交”“确定”。
3. **动作一致**：按钮文案与操作成功后的 `#toast` 反馈保持一致（如点击“保存设置”→ 提示“站点设置已更新”）。
4. **错误处理**：报错信息直接说明原因与下一步建议，不甩锅、不道歉、不暴露堆栈。

---

## 7. 后续开发自检清单（PR / 变更前必查）

- [ ] 新增样式全部写在 `dist/portal.css` 对应分区，未引入新的内联 `style="..."` 或 `!important`。
- [ ] 所有颜色、圆角、阴影均使用 `--p-*` 变量，未硬编码泛蓝边框色或低对比度灰字。
- [ ] 所有新增状态 key 已映射到 `.status` 的 5 类语义色之一。
- [ ] 表单、表格、详情页在 `1440px` 桌面端与 `390px` 移动端均无横向溢出，按钮与链接基线对齐。
- [ ] 涉及金额、数量、时间、单号的展示已保持清晰可读，无低于 `12px` 的文字。
- [ ] 修改静态文件或模板后，已运行项目自动化测试并通过浏览器实测。

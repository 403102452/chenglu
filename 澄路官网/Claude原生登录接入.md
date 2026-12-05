# Claude 原生登录接入

本功能面向已经绑定客户端的设备，不使用官网密码重复登录，也不把邮箱密码或 Session Key 交给设备登录窗口。用户在“我的账号”点击一键登录后，客户端申请设备专属短票据，打开隔离的 Claude 窗口，自动填写邮箱、收取验证码或登录链接，再核对登录身份并回写后台。邮件凭据和验证码不在客户界面展示。

一键登录入口要求后台已为账号启用 `client_login` 与 `email_login`。设备撤销、换绑、账号重分配、退款、配置变化均会使已领取的短授权失效。官方出现人机或身份验证时显示待处理，不绕过，也不记录为登录完成。

## 服务器配置

沿用 `CHENGLU_INTEGRATIONS` 指向的服务器私有 JSON。当前 Cloudflare → Gmail 转发使用既有 `mail` 与 `pickup.forwarded` 配置，无需再次申请邮箱或为每个别名配置密码。服务检查域名、转发目的邮箱、`customer_login_enabled`、Gmail 程序凭据与 Claude 发件规则；查询仅限该已分配账号和本次登录开始后的邮件。Gmail 发件验证、动态官方发件地址规则、只读查询和垃圾箱检查均复用官网取件实现。

旧 Migadu 独立邮箱仍可使用 `pickup.accounts`。以下示例仅表达旧模式结构，不是已验证的真实邮箱或发件地址：

```json
{
  "pickup": {
    "imap_host": "imap.migadu.com",
    "accounts": {
      "库存账号ID": {
        "imap_password_file": "/srv/chenglu/runtime/private/secrets/claude-mailbox-password",
        "allowed_senders": ["请替换为确认过的完整官方地址@anthropic.com"]
      }
    }
  }
}
```

密码文件权限必须为 0600，仅服务器读取。IMAP 用户名来自已分配库存账号的注册邮箱；不从客户端接收。发件地址必须是 Anthropic 官方域名下的完整邮箱地址（`anthropic.com` 或 `mail.anthropic.com`），不接受通配符。应按实际收到并核实的官方邮件配置，不能把示例占位地址当成可用配置。

两种模式均使用验证证书的 TLS 993。自动登录新入口使用 Gmail，支持六位验证码和已允许的 Claude 登录链接。旧 `login/start`、`poll` 路径保留 Migadu/转发 Magic Link 适配供兼容调用；其中 Gmail 不支持团队邀请。旧 Migadu 模式的 `/join` 地址仅用于显示邀请标志，实际邀请链接仍必须在本次等待窗口收到。

## API

所有 `/api/client/device/` 路由使用 `Authorization: Bearer <deviceToken>`，并重新验证设备、客户、订单、授权与账号权益。没有浏览器 Origin 的原生请求可用，网页请求不能借此绕过设备凭据。

| 方法和路径 | 用途 |
|---|---|
| GET `/api/client/device/ai-accounts` | 安全字段账号列表及近期只读历史 |
| POST `/api/client/device/ai-accounts/launch` | 只为本设备所属账号签发 60 秒单次自动登录票据 |
| POST `/api/client/account-login/claim` | 消费票据，领取最长 5 分钟的账号限定授权；设备模式不返回 Session Key |
| POST `/api/client/account-login/mail` | 自动读取本次登录邮件，需短授权；不返回邮箱凭据或正文 |
| POST `/api/client/account-login/status`、`report` | 核对有效性、回写登录状态；已登录会话续租仍检查设备与订单 |
| POST `/api/client/device/ai-accounts/login/start` | accountId、kind=login/invite；设备每小时最多 10 次，账号只有一个活动等待 |
| POST `/api/client/device/ai-accounts/login/poll` | requestId；waiting / ready / ended，一次交付 |
| POST `/api/client/device/ai-accounts/login/cancel` | 取消本设备等待 |
| POST `/api/client/device/web-login` | target=orders/tickets/renew；60 秒单次票据 |
| POST `/api/client/web-login/consume` | 官网免登页面消费短票据并设置现有客户会话 Cookie |

Magic Link 不写数据库，只保存等待状态和摘要（Migadu 使用 Message-ID，Gmail 使用收件账号与链接的摘要，避免同一链接跨文件夹或重复转发后再次交付）。官网短票据仅存摘要，绑定签发时的设备令牌摘要、客户与授权；片段从浏览器地址栏立即移除后再消费，原始票据不进入 URL 查询参数。

`client_customer_status.banned` 为设备登录的客户封禁状态；设备表 `client_devices.revoked` 为撤销状态。启用现有订单/授权停用、到期与退款控制仍会即时阻断，不需要只依赖 UI 隐藏账号。

## 验证

2026-12-05：先完成设备接口 Gmail 兼容，再接通设备自动登录票据与原生窗口。新增 5 项设备自动登录 HTTP 测试、17 项既有官网登录回归、5 项本机网关测试通过；WebKit 21 项合成页面检查覆盖邮箱自动填写、验证码提交与登录身份核对。测试不连接真实邮箱或 Claude；实际线路上的官方登录仍待验收，不能把合成页面通过记为真实登录成功。

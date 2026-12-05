#!/usr/bin/env python3
# -*- coding: utf-8 -*-
import json
from pathlib import Path
from zipfile import ZipFile,ZIP_DEFLATED
root=Path(__file__).resolve().parents[1]
out=root/'artifacts';out.mkdir(exist_ok=True)
readme='''后台队列执行器（macOS/Linux）：配置后运行 python supply_worker.py --apply --watch --limit 10。后台账号供给直接提交注册/检查任务，无需导入导出。中断后重启同一执行器只回传已保存结果，不重复注册；日志和档案应保留在私有目录。

安装 Python 3.9 或以上版本，然后执行：
python -m venv .venv
Windows: .venv\\Scripts\\python -m pip install -r requirements.txt
Windows: .venv\\Scripts\\python -m playwright install chromium
macOS/Linux: .venv/bin/python -m pip install -r requirements.txt
macOS/Linux: .venv/bin/python -m playwright install chromium

从澄路后台导出注册任务 JSON 放入此目录。
先预演：python register_accounts.py --jobs 注册任务.json
确认环境后：python register_accounts.py --jobs 注册任务.json --apply --limit 1
此处 python 使用上方虚拟环境解释器路径。
网络如需指定代理，在 registration-config.json 的 proxy_server 填写地址。

mailboxes 按完整邮箱配置 password_file 与 allowed_senders。
password_file 是此邮箱的 IMAP 密码文件，Unix 权限须为 600。
allowed_senders 是实际官方注册邮件的完整发件地址列表，不能使用通配符。
Claude 已核实的动态发件地址可改用 forwarded_mailbox.sender_profiles：{"claude":"anthropic-login-v1"}。该固定规则仅支持 Gmail 验签通过的 mail.anthropic.com 登录邮件；不会放行任意发件域名。
Gmail 自动查询收件箱、所有邮件及垃圾邮件，按当前账号与本次请求时间筛选，不改变已读状态。
脚本尝试填写邮箱并推进普通下一步；出现唯一验证码框时尝试自动读取并填写。
等待新邮件时可输入 c 再次取件；不打印验证码，也不保存完整邮件。
密码、手机验证、人机验证和协议确认仍按官方页面完成；不绕过挑战。
注册成功后在官方页面核对邮箱，再回终端确认。
结果位于 registration-results/results.json；较大批次按 results-part-*.json 分片导入。
回到后台导入结果，完成会员充值后确认权益。
浏览器档案 .registration-profiles 含登录状态，不要上传或交付给客户。

Cloudflare 转发模式：在 forwarded_mailbox 配置域名、Gmail 登录地址、应用专用密码文件和各产品完整发件地址。
先收到一封真实官方邮件确认发件地址；Gmail 取件要求该发件域名通过 Gmail 邮件认证。
自动执行：python register_accounts.py --jobs 注册任务.json --apply --auto --limit 10 --capture-session-key
自动回填：填写 portal 内的官网 HTTPS 根地址和管理员身份，再增加 --submit。
本机可使用 http://127.0.0.1:4178；远程必须 HTTPS。凭据文件权限 600，不能放进公开目录。
每个任务默认最多等待 120 秒；挑战、协议、手机验证或无法核验成功时保存 needs_action。
成功核对后可收录当前任务专用浏览器的 Claude sessionKey；不会读取日常浏览器。
出口 IP 是本任务浏览器检测值；registered_at 是本次成功核验时间，不是官方确认的创建时间。
含会话凭据的结果 JSON 属于私密文件（权限 600），后台导入后加密保存，不要分享该文件。
待处理报告导入后，后台重新导出新任务继续；不要重复提交已经变化的旧任务。
'''
with ZipFile(out/'澄路注册助手.zip','w',ZIP_DEFLATED) as z:
    z.write(root/'scripts/supply_worker.py','supply_worker.py')
    z.write(root/'scripts/register_accounts.py','register_accounts.py')
    z.write(root/'requirements-registration.txt','requirements.txt')
    z.write(root/'mailbox_codes.py','mailbox_codes.py')
    z.writestr('registration-config.json',json.dumps({'proxy_server':'','profile_root':'.registration-profiles','mailboxes':{},'forwarded_mailbox':{'domain':'example.com','imap_host':'imap.gmail.com','login_address':'owner@gmail.com','password_file':'private/gmail-app-password.txt','allowed_senders':{'claude':[]},'sender_profiles':{}},'portal':{'base_url':'','email':'','password_file':'private/admin-password.txt'}},indent=2))
    z.write(root/'账号供给自动化说明.md','账号供给自动化说明.md')
    z.writestr('使用说明.txt',readme)
print(out/'澄路注册助手.zip')

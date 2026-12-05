# 交付计划与证据

总方案：`../../澄路/交付总控/澄路完整建设方案.md`。

`launch-plan.json` 是 24 项交付依赖。`launch-evidence.json` 是维护记录；部署打包只复制空的 `launch-evidence.example.json`，不会把本机通过记录当成新服务器已验收。

维护人员实际完成检查后，在 `evidence/` 保存脱敏回执，然后记录：

```json
{
  "version": 1,
  "records": {
    "S02": {
      "result": "passed",
      "environment": "staging",
      "checked_at": "带时区的真实检查时间",
      "reviewer": "实际检查人",
      "artifact": "相对evidence目录的脱敏回执文件",
      "sha256": "该文件的实际SHA256"
    }
  }
}
```

禁止把密码、密钥、真实账号登录资料或完整原始生产日志保存到此目录；禁止未实测就填 passed。`environment` 必须匹配计划允许的环境，时间必须可解析且在有效期内。校验文件完整性不等于检查器独立证明了供应商的服务质量；它保存的是维护人员已完成的验收记录。

```sh
.venv/bin/python -B scripts/check_launch_readiness.py --phase single_mac
.venv/bin/python -B scripts/check_launch_readiness.py --phase customer_pilot --format json
```

检查完全只读，不打开数据库、不初始化账号、不发送邮件、不付款、不调用供应商。输出本机接入配置缺项与证据依赖；正式服务器状态需要在对应环境实际核查。

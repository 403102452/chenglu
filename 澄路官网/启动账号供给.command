#!/bin/zsh
set -e
cd -- "${0:A:h}"
print '澄路账号供给执行器：领取后台已提交任务，串行执行并自动回填。'
print '任务只来自后台账号供给；不会导入日常浏览器中的个人账号。'
print '需要官网服务已启动；关闭此窗口后，下次启动只回填未提交结果，不重复注册。'
if [[ ! -x .venv/bin/python || ! -f registration-config.local.json ]]; then
  print '缺少 Python 环境或本机执行器配置，请联系维护人员。'
  exit 1
fi
exec .venv/bin/python -B scripts/supply_worker.py --config registration-config.local.json --apply --watch --limit 1

#!/usr/bin/env bash
# 真实账单数据守卫（H13）
#
# 推送范围内的源码 / 测试里不允许出现真实账单原文的特征。
# 这里只用「结构特征」判断，**不含任何真实值**——真实值清单只存在于本地
# D:\开发\.gh\deny-real-data.txt（不在仓库里），由 _push_now.ps1 在推送前拦截。
# CI 这一层负责兜底：万一本机守卫被绕过，也不会把账单原文带进构建产物。
#
# 规则：
#   1) 邮箱域名白名单：只允许 example.com / example.org / example.net
#   2) 16–19 位连续数字（银行卡号）；纯占位（全同数字，如 0000000000000000）放行；
#      紧邻小数点的数字（Decimal 边界值 92233720368547758.07 之类）放行
#   3) 掩码手机号形状：1[3-9]x 开头 + 3 个以上星号
#   4) 掩码证件 / 卡号形状：非 0 开头 + 6 个星号 + 4 位数字
#   5) 车牌形状：赣X + 5 位；占位车牌「赣A00000」放行
#
# 只扫源码类文件（.swift / .plist / .yml / .md / .py），不扫 Assets 里的 .json——
# 否则 bank_yeb@1x.png 这类文件名会被邮箱规则误判。
set -uo pipefail

INC=(--include='*.swift' --include='*.plist' --include='*.yml' --include='*.md' --include='*.py')
# 2026-12-16 扩范围：仓库根的 01–04 / DEV.md 也在推送范围内、同样公开可读，
# 也可能被人贴进真实账单片段，所以一并扫描。
# 2026-12-17 再扩范围：.github/workflows/build.yml 与 scripts/*.py 同样在推送范围内。
# scripts/*.sh 仍不扫：build-ipa.sh 里的图标文件名（xxx@2x.png / xxx@3x.png）会被
# 邮箱规则误判；本机黑名单层（_push_now.ps1）按扩展名扫全树，不受此限。
SCOPE=(Ledger LedgerTests project.yml ./*.md .github scripts)
fail=0

scan() { grep -rIn "${INC[@]}" "$@" "${SCOPE[@]}" 2>/dev/null; }

echo "== 1) 邮箱域名白名单 =="
# 本地部分允许星号：账单里的掩码邮箱（1xx***@域名）也要能命中
# 注意：注释里不要写真实形状的示例串，否则本机黑名单会命中本文件自身。
mail_hits=$(scan -E '[A-Za-z0-9._%+*-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' | grep -vE '@example\.(com|org|net)' || true)
if [ -n "$mail_hits" ]; then
  echo "$mail_hits"
  echo "::error::发现非 example 域名的邮箱地址（疑似真实账单导出）"
  fail=1
fi

echo "== 2) 16–19 位连续数字（疑似银行卡号）=="
digit_hits=$(scan -oE '(^|[^0-9.])[0-9]{16,19}([^0-9.]|$)' || true)
if [ -n "$digit_hits" ]; then
  for n in $(printf '%s\n' "$digit_hits" | grep -oE '[0-9]{16,19}' | sort -u); do
    distinct=$(printf '%s' "$n" | fold -w1 | sort -u | tr -d '\n' | wc -c | tr -d ' ')
    if [ "$distinct" -gt 1 ]; then
      echo "$n"
      echo "::error::发现疑似银行卡号（16–19 位非占位数字）"
      fail=1
    fi
  done
fi

echo "== 3) 掩码手机号形状 =="
phone_hits=$(scan -E '1[3-9][0-9]\*{3,}' || true)
if [ -n "$phone_hits" ]; then
  echo "$phone_hits"
  echo "::error::发现掩码手机号形状（疑似真实账单导出）"
  fail=1
fi

echo "== 4) 掩码证件 / 卡号形状 =="
mask_hits=$(scan -E '[1-9A-Za-z]\*{6}[0-9]{4}' || true)
if [ -n "$mask_hits" ]; then
  echo "$mask_hits"
  echo "::error::发现掩码卡号形状（疑似真实账单导出）"
  fail=1
fi

echo "== 5) 车牌形状 =="
plate_hits=$(scan -E '赣[A-Z][0-9A-Z]{5}' | grep -v '赣A00000' || true)
if [ -n "$plate_hits" ]; then
  echo "$plate_hits"
  echo "::error::发现非占位车牌（疑似真实账单导出）"
  fail=1
fi

if [ "$fail" -eq 0 ]; then
  echo "guard ok: 推送范围内未发现真实账单特征"
fi
exit "$fail"

#!/usr/bin/env bash
# Claudeの実行が失敗したとき、失敗したジョブのログから原因を見分けて、対象のIssue・PRに通知する。
# ログの中身はコメントに貼らない。分類の結果とリンクだけを書く。
set -euo pipefail

REPO="$GITHUB_REPOSITORY"
ATTEMPT="${GITHUB_RUN_ATTEMPT:-1}"

# 失敗したジョブのログの末尾から原因を分類する（missing / invalid / limit / unknown）
classify() {
  local text="$1"
  if grep -qiE 'Environment variable validation failed|Either ANTHROPIC_API_KEY, CLAUDE_CODE_OAUTH_TOKEN' <<<"$text"; then echo missing
  elif grep -qiE 'authentication_error|invalid.*(api key|token)|OAuth token has expired|\b401\b' <<<"$text"; then echo invalid
  elif grep -qiE 'usage limit|rate.?limit|limit reached|hit your limit|\b429\b|overloaded' <<<"$text"; then echo limit
  else echo unknown
  fi
}

cause=unknown
link="$RUN_URL"
found=''
while IFS=$'\t' read -r id url; do
  [ -n "$id" ] || continue
  log=$(gh api "repos/$REPO/actions/jobs/$id/logs" 2>/dev/null | tail -n 3000 || true)
  c=$(classify "$log")
  # 最初に失敗したジョブのリンクを使い、原因は見分けられたものを優先する
  if [ -z "$found" ]; then link="$url"; found=1; fi
  if [ "$cause" = unknown ] && [ "$c" != unknown ]; then cause=$c; link="$url"; fi
done < <(gh api --paginate "repos/$REPO/actions/runs/$GITHUB_RUN_ID/attempts/$ATTEMPT/jobs" \
  --jq '.jobs[] | select(.conclusion == "failure") | [.id, .html_url] | @tsv' 2>/dev/null || true)

case "$cause" in
  missing) msg="Claudeを起動できませんでした。シークレット \`CLAUDE_CODE_OAUTH_TOKEN\` が登録されていないようです。手元で \`claude setup-token\` を実行してトークンを発行し、\`gh secret set CLAUDE_CODE_OAUTH_TOKEN -R $REPO\` で登録してから、[ワークフローの実行]($link) の「Re-run failed jobs」で再実行してください。" ;;
  invalid) msg="Claudeの認証に失敗しました。\`CLAUDE_CODE_OAUTH_TOKEN\` が無効か期限切れのようです。\`claude setup-token\` でトークンを再発行し、\`setup.sh rotate-token\` で差し替えてから、[ワークフローの実行]($link) の「Re-run failed jobs」で再実行してください。" ;;
  limit) msg="Claudeの実行が失敗しました。Maxの利用上限に達した可能性があります。上限が戻ったら、[ワークフローの実行]($link) の「Re-run failed jobs」で再実行してください。" ;;
  *) msg="Claudeの実行が失敗しました。原因を見分けられませんでした。[失敗したジョブのログ]($link) を確認してください。原因を直したら、[ワークフローの実行]($RUN_URL) の「Re-run failed jobs」で再実行できます。" ;;
esac

body="$MENTION $msg

<!-- devflow:failure -->"
for n in $(jq -rn --argjson a "$(jq -cs 'add' <<<"$TARGETS")" '$a | unique | .[]'); do
  gh issue comment "$n" -R "$REPO" --body "$body"
done

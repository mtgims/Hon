#!/bin/sh
# Fails when credential-shaped strings are present. Never prints the values.
#   tool/check_secrets.sh            tracked files and full history
#   tool/check_secrets.sh --staged   only what is about to be committed
P='(pass_?hash|member_?id|session_?id|api_?key|secret)["'"'"' ]*[=:]["'"'"' ]*[0-9a-zA-Z]{12,}|Authorization["'"'"': ]+(Key|User|Bearer|Basic) +[A-Za-z0-9_-]{12,}|-----BEGIN [A-Z ]*PRIVATE KEY|gh[pousr]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{50,}'
if [ "$1" = "--staged" ]; then
  bad=$(git diff --cached --name-only --diff-filter=ACM | while read -r f; do
    git show ":$f" | grep -qIE "$P" && echo "$f"; done)
else
  bad=$(git grep -lIE "$P" -- . ; git log --all --format=%h -G"$P" --extended-regexp 2>/dev/null | sed 's/^/commit /')
fi
bad=$(echo "$bad" | grep -v '^$')
[ -z "$bad" ] && exit 0
echo "Possible credentials in:" >&2; echo "$bad" >&2; exit 1

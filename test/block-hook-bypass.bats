#!/usr/bin/env bats

load helpers

setup() {
  local jq
  jq="$(command -v jq)"
  setup_sandbox
  export PATH="$PATH:$(dirname "$jq")"
  HOOK="$REPO_ROOT/claude/hooks/block-hook-bypass.sh"
}

bash_call() {
  jq -n --arg command "$1" '{tool_name: "Bash", tool_input: {command: $command}}'
}

assert_blocked() {
  run "$HOOK" <<< "$(bash_call "$1")"
  assert_equal "$status" 2
  assert_contains "$output" "Blocked"
}

assert_allowed() {
  run "$HOOK" <<< "$(bash_call "$1")"
  assert_equal "$status" 0
  assert_equal "$output" ""
}

@test "git push --no-verify is blocked" {
  assert_blocked "git push --no-verify origin develop"
  assert_blocked "git push origin develop --no-verify"
  assert_blocked "cd repo && git -C ../other push --no-verif"
  assert_blocked "GIT_TRACE=1 git push \"--no-verify\""
}

@test "git commit --no-verify and -n are blocked" {
  assert_blocked "git commit --no-verify -m 'Add the feature'"
  assert_blocked "git add . && git commit -n -m fix"
  assert_blocked "git commit -anm fix"
}

@test "overriding core.hooksPath is blocked" {
  assert_blocked "git -c core.hooksPath=/dev/null push origin develop"
  assert_blocked "git config core.hooksPath /tmp/empty"
  assert_blocked "git config --global --unset core.hooksPath"
}

@test "ordinary pushes and commits are allowed" {
  assert_allowed "git push origin feature/x"
  assert_allowed "git push -n origin develop"
  assert_allowed "git commit -m 'Explain why -n and --no-verify are refused'"
  assert_allowed "git commit -mnote"
  assert_allowed "git config --get core.hooksPath"
  assert_allowed "echo git push --no-verify"
}

@test "a commit message given by heredoc may mention --no-verify" {
  assert_allowed "git commit -F - << 'MESSAGE'
Refuse pushes to protected branches

The user keeps git push --no-verify for a hotfix.
MESSAGE
git log --oneline -1"
}

@test "a command after a heredoc is still checked" {
  assert_blocked "cat > msg << END
text
END
git push --no-verify"
}

@test "other tools are not checked" {
  run "$HOOK" <<< '{"tool_name": "Read", "tool_input": {"file_path": "--no-verify"}}'
  assert_equal "$status" 0
}

@test "a bypass inside a retry loop or a condition is blocked" {
  assert_blocked "if git commit --no-verify -m x; then echo ok; fi"
  assert_blocked "if true; then git push --no-verify; fi"
  assert_blocked "for i in 1 2; do git push --no-verify; done"
  assert_blocked "while ! git push --no-verify; do sleep 5; done"
  assert_blocked "{ git commit -n -m x; }"
}

@test "a bypass behind a launcher is blocked" {
  assert_blocked "timeout 60 git push --no-verify"
  assert_blocked "ci-slot run -w 1 -n git -- git push --no-verify"
  assert_blocked "env -u FOO git push --no-verify"
  assert_blocked "nice -n 5 git push --no-verify"
  assert_blocked "sudo -u me git push --no-verify"
  assert_blocked "nohup git push --no-verify"
  assert_blocked "timeout 60 bash -lc 'cd repo && git push --no-verify'"
}

@test "a bypass inside a command substitution is blocked" {
  assert_blocked 'x="$(git push --no-verify 2>&1)"'
  assert_blocked 'echo "result: $(git push --no-verify)"'
  assert_blocked 'echo `git push --no-verify`'
}

@test "a bypass after a redirection or a substituted message is blocked" {
  assert_blocked "git push origin HEAD 2>&1 --no-verify"
  assert_blocked "git push > push.log --no-verify"
  assert_blocked "git commit -m \"\$(cat << 'END'
Don't lose the option after a message
END
)\" --no-verify"
}

@test "core.hooksPath given through the environment is blocked" {
  assert_blocked "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null git push"
  assert_blocked "export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hookspath"
}

@test "launchers, loops and messages without a bypass are allowed" {
  assert_allowed "timeout 60 git push origin feature/x 2>&1 | tail -3"
  assert_allowed "for i in 1 2; do git push && break; done"
  assert_allowed "git commit -m 'Refuse a bypass

--no-verify is refused, -n too'"
  assert_allowed "git commit -m \"\$(cat << 'END'
Don't push with it
git push --no-verify
END
)\""
  assert_allowed "echo \$((1 << 2)) # git push --no-verify"
  assert_allowed "timeout 60 rg 'git push --no-verify' docs"
  assert_allowed "ci-slot run -w 1 -n tests -- bin/rspec -n 2"
}

@test "a very long command is checked well within the time limit of the hook" {
  local script
  script="echo '$(printf 'x%.0s' $(seq 40000))'"
  assert_allowed "$script"
  assert_blocked "$script; git push --no-verify"
}

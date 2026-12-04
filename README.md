# z

A patched build of [peachq](https://github.com/peachq-org/peachq): rayforce
upstream sync + memory-behavior work + de-branded `z` binary.

    ./apply.sh      # clone peachq at the pinned HEAD, apply patches/, build, smoke-test
    ./update.sh     # rebase the series onto a newer peachq HEAD

See AGENTS.md for the full playbook (sync-wave mechanics, fork boundaries,
what each patch carries).

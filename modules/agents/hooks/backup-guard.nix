{ config, lib, ... }:
let
  inherit (config.flake.lib.agents) scratchDir;
  sessionId = "0123abcd-0000-4000-8000-000000000000";
  tmp = "${scratchDir}/sessions/${sessionId}";
  bash = command: {
    tool_name = "Bash";
    cwd = "/repo";
    session_id = sessionId;
    tool_input = { inherit command; };
  };
  write = file_path: {
    tool_name = "Write";
    cwd = "/repo";
    session_id = sessionId;
    tool_input = { inherit file_path; };
  };
  patch = body: {
    tool_name = "apply_patch";
    cwd = "/repo";
    session_id = sessionId;
    tool_input.command = "*** Begin Patch\n${body}\n*** End Patch";
  };
  agyCall = name: args: {
    conversationId = sessionId;
    cwd = "/repo";
    hookEventName = "PreToolUse";
    toolCall = {
      id = "t1";
      inherit name args;
    };
  };
in
{
  flake.lib.agents._internal.hooks.raw.backup-guard = {
    name = "backup-guard";
    event = "PreToolUse";
    timeout = 10;
    package =
      pkgs:
      pkgs.writeShellApplication {
        name = "agent-backup-guard";
        runtimeInputs = [
          (pkgs.python3.withPackages (ps: [
            ps.tree-sitter
            ps.tree-sitter-bash
          ]))
        ];
        text = ''
          exec python3 -I ${./backup-guard.py} ${lib.escapeShellArg scratchDir}
        '';
      };

    antigravity.matcher = "run_command|write_file";
    claude.matcher = "Bash|Write";
    codex.matcher = "Bash|apply_patch";

    tests = {
      deny =
        map bash [
          "cp foo.nix foo.nix.bak"
          "cp foo{,.bak}"
          "cp -a ~/.claude ~/.claude.bak"
          "cp build.js build.js.pre-recheck"
          "mv default.nix default.nix.old"
          "cp config.json config-old.json"
          "cp a.toml a.20261210.toml"
          "cd /data/x && cp -p deck.pptx pre-powerpoint/"
          "rsync -a dir/ dir-backup/"
          "cat a.json > a.json.orig"
          "jq . a.json > a.json.bak"
          "F=/data/x; cp $F/a.txt $F/a.txt.keep"
          "sudo cp /etc/hosts /etc/hosts.bak"
          "timeout 5 cp x x~"
          "cp --backup=numbered a b"
          "sed -i.bak 's/a/b/' file"
          "perl -pi.orig -e 's/a/b/' f"
          "tar czf nixos-20261210.tar.gz nixos"
          "zip -r src-backup.zip src"
          "git branch backup/webfetch-pre-move 0d5e6a9d"
          "git branch main-backup"
          "git branch -c main main2"
          "git branch snapshot-20261210 HEAD"
          "git tag pre-rebase"
          "git switch -c main-backup"
          "git checkout -b backup/foo"
          "git worktree add /home/vx/trees/snapshot-20261112 main"
          "git worktree add --detach /data/agents/larp/old-c3d8bfe c3d8bfe"
          "git clone ~/nixos ~/nixos-copy"
          "git bundle create /data/repo.bundle --all"
          "echo $(cp a a.bak)"
          "cp -r repo /data/agents/backups/"
          "for f in *.nix; do cp \"$f\" \"$f.bak\"; done"
          "(cd /tmp); cp config config.bak"
          "pushd /tmp; popd; cp config config.bak"
          "result=$(cp config config.bak)"
          "mkdir -p backups && cp config backups"
          "cp restore.sh restore.sh.r2"
          "rsync -a src/ backups/"
          "rsync host:/etc/config /repo/config.bak"
          "rsync -a --backup --backup-dir=/repo/old src/ /tmp/dst/"
          "git archive HEAD > snapshot.zip"
          "git switch --orphan backup/main"
          "git push origin HEAD:refs/heads/backup/x"
          "cd \"$R\" && git branch backup/x HEAD"
          "apply_patch <<'EOF'\n*** Begin Patch\n*** Add File: notes.md.orig\n+x\n*** End Patch\nEOF"
          "tar -czf - src > src-20261210.tar.gz"
          "git push origin backup/x"
          "prepare() { cd /tmp; }; cp config config.bak"
          "make && cd build && cp a a.bak"
          "cat > a <<'EOF' && cp b b.bak\nx\nEOF"
          "perl -lpi.bak -e 's/a/b/' f"
          "rsync -a -T /var/tmp/rs config.nix backups/"
          "timeout 30 bash -c 'cp foo.nix foo.nix.bak'"
          "git worktree add /home/vx/trees/nixos-backup main"
          "make && cd build; cp config.nix config.nix.bak"
          "perl -0777pi.bak -e 's/a/b/' config"
          "bash -euc 'cp foo.nix foo.nix.bak'"
          "timeout 30 bash -lc 'cp foo.nix foo.nix.bak'"
          "bash -c -x 'cp a a.bak'"
          "(cd /tmp) > /dev/null; cp config config.bak"
          "if false; then cd /data/x; fi; cp config config.bak"
          "git clone project.git project-backup"
          "ln -sb /tmp/source"
          "zip -r - src > src-backup.zip"
          "git push --repo=origin HEAD:refs/heads/backup/x"
          "git clone /src/project.git /work/backups/project.git"
          "bash -eo pipefail -c 'cp a a.bak'"
          "if test -d x; then cd /tmp; else cp a a.bak; fi"
          "case $x in a) cd /tmp;; b) cp a a.bak;; esac"
        ]
        ++ [
          ((bash "git push origin HEAD:refs/heads/backup/x") // { cwd = "/tmp/clone"; })
          (write "/repo/x.nix.bak")
          (patch "*** Add File: notes.md.orig\n+x")
          (patch "*** Update File: a.nix\n*** Move to: a.nix.old\n@@\n-x\n+y")
          (agyCall "run_command" { CommandLine = "cp a.nix a.nix.bak"; })
          (agyCall "write_file" {
            Path = "/repo/a.nix.bak";
            Content = "x";
          })
        ];
      allow = [
        "not json"
        "[]"
        ""
        {
          tool_name = "Bash";
          tool_input = { };
        }
        (write "/repo/modules/home-manager/backup-file.nix")
        (write "${tmp}/x.bak")
        (patch "*** Add File: modules/backup.nix\n+x")
      ]
      ++ map bash [
        "ls"
        "cp template.nix new-module.nix"
        "cp foo.nix.bak foo.nix"
        "mv foo.tmp foo"
        "cp config.example.toml config.toml"
        "cp a.yaml a.yaml.example"
        "cp README README.md"
        "cp -r src src-tauri"
        "cp foo.nix $TMPDIR/foo.nix.bak"
        "cp foo.nix ${tmp}/foo.nix.bak"
        "cp a ${scratchDir}/sessions/.harness/claude-1000/p/s/scratchpad/a.orig"
        "cp result/bin/x ~/.local/bin/x"
        "cp a.txt data/2026-11-15/"
        "cp make-fixtures.sh make-fixtures.client-copy.sh"
        "mv evidence/x/y.json /data/t/.cleanup-keep/evidence/x/y.json"
        "cat > f <<'EOF'\ncp a a.bak\nEOF"
        "echo 'cp a a.bak'"
        "ssh host 'cp a a.bak'"
        "sbx exec vm -- cp a a.bak"
        "cp $X $Y"
        "git branch"
        "git branch -vv"
        "git branch -r --contains abc"
        "git branch --show-current"
        "git branch -D old-feature"
        "git branch -m a b"
        "git branch -u origin/main"
        "git branch -f main origin/main"
        "git branch feature/x origin/main"
        "git -C /home/vx/nixos branch keep-this"
        "git branch -l 'fix/*'"
        "cp libfoo.so libfoo.so.1"
        "perl -l -pe 1 f"
        "git push --dry-run origin HEAD:refs/heads/backup/x"
        "git worktree add /home/vx/trees/nixos/fix-restic-backup -b fix/restic-backup"
        "git -C ${tmp}/clone branch scratch"
        "git switch -c feat/backup-guard"
        "git worktree add -b fix/getflake-untracked-copy /home/vx/trees/fix-x origin/main"
        "git worktree add /home/vx/trees/pr-12 fix/pr-12"
        "git worktree add --detach /data/agents/topic/wt v1.2"
        "git worktree add --detach ${tmp}/head HEAD"
        "git tag v1.2.3"
        "git tag -l"
        "git clone https://github.com/a/b.git"
        "tar xzf x.tar.gz"
        "tar czf release.tgz dist"
        "sed -i 's/a/b/' f"
        "perl -pi -e 's/a/b/' f"
        "perl -I/lib/x -pe 1 f"
        "mkdir -p modules/apps/restic-backup"
        "install -Dm644 a.conf /etc/a.conf"
        "mv app.js app.js.map"
        "cp nginx.conf nginx.conf.new"
        "touch -r reference.bak output"
        "zip -d src-backup.zip obsolete.txt"
        "rsync -aS src/ /repo/dst/"
        "rsync --dry-run -a src/ src-backup/"
        "cat a.json 2> a.json.err"
        "git -C \"$REPO\" branch topic"
        "git switch -c feat/restic-backup"
        "git switch -c refactor/drop-old"
        "git tag v1.0.0-pre.1"
        "git bundle create - --all > \"$TMPDIR/repo.bundle\""
        "cp $TMPDIR/failures.json /data/t/failures-all-original-runs.json"
        "cp --backup=none a b"
        "git push origin :refs/heads/backup/x"
        "git bundle create --version=2 \"$TMPDIR/repo.bundle\" --all"
        "false && cd /tmp; cp config config.bak"
        "sudo -D /tmp cp config config.bak"
        "mkdir -p //tmp/build"
        "rsync -a ${tmp}/src/ /data/agents/topic/backups/"
        "perl -0777 -pi -e 's/a/b/' config"
        "bash script.sh -c 'cp a a.bak'"
        "ln -s /tmp/source"
        "ln -s --backup=none /tmp/source"
        "D=/repo; for D in /tmp; do :; done; cp a \"$D/a.bak\""
        "git -C /tmp/clone push /tmp/target.git HEAD:refs/heads/backup/x"
        "git push /tmp/target.git HEAD:refs/heads/backup/x"
      ];
      # Antigravity calls the guard does not deny get no reply at all.
      abstain = [
        (agyCall "run_command" { CommandLine = "cp a.nix b.nix"; })
        (agyCall "run_command" { })
        (agyCall "write_file" {
          Path = "/repo/a.nix";
          Content = "x";
        })
      ];
    };
  };
}

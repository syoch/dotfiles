# AGENTS.md - syoch/dotfiles

## 作業規範 (Agent Architecture)

- `agent-arch.md` — AIエージェントの作業環境アーキテクチャと行動規範の定義 (§1-4)。本リポジトリの作業はこれに準拠する。
- グローバル行動規範 (`~/.config/opencode/AGENTS.md`) は `modules-hm/apps/opencode/AGENTS.global.md` から管理される。
- ユーザースコープのスキルカタログは `~/.agents/`（本リポジトリ `config/agents/` へのシンボリックリンク）、プロジェクトスコープは `./.agents/` に配置する。

## What this repo is

Nix flake-based system configuration for multiple machines: desktop (syoch-nix), home server (sv01), rescue ISO, and Nix-on-Droid phone. Consumed by `syoch/infrastructure` as a flake input (`syoch-infra`).

## CRITICAL: pwd requirement

All `nix` commands require `pwd` at repository root (`~/dotfiles`). `flake.nix` lookup fails from subdirectories.

## Key commands

```bash
# pwd = ~/dotfiles (REQUIRED)
sudo nixos-rebuild switch --flake ~/dotfiles -j $(nproc --ignore=1)   # Local rebuild
nixos-rebuild switch --flake .#sv01 --sudo --ask-sudo-password --target-host syoch@100.96.100.1   # Remote sv01
nix run home-manager/master -- switch --flake .   # Home Manager only (no sudo)
nix flake update && make rebuild-hm && make rebuild   # Full upgrade
```

## Machine outputs

| Flake output | Machine | Role |
|---|---|---|
| `nixosConfigurations.syoch-nix` | Desktop | Hyprland, Docker, libvirtd |
| `nixosConfigurations.sv01` | Server | NAS, Nextcloud, Portal, router |
| `packages.x86_64-linux.iso` | Rescue | Bootable ISO (`nix build .#iso`) |

## Directory structure

- `modules-nixos/` — Reusable NixOS system modules (sshd, tailscale, router, etc.)
- `modules-hm/` — Home Manager user modules (zsh, git, hyprland, ags, etc.)
- `components/host/syoch-nix/` — Desktop-specific config
- `components/host/sv01/` — Server-specific config (imports `syoch-infra.nixosModules.syoch-portal`)
- `components/droid/p30t/` — Nix-on-Droid phone
- `config/` — App configs symlinked by HM (hypr, wezterm, ags)
- `keys/` — SOPS age key derivation from SSH keys

## Secrets (SOPS)

```bash
make edit-secrets          # Edit local secrets (VS Code)
make edit-secrets-sv01     # Edit sv01 secrets
make update-keys           # Re-derive age keys after SSH rotation
```

Encrypted: `components/host/syoch-nix/secrets.yaml`, `components/host/sv01/secrets.yaml`

## Gotchas

- `rebuild` and `rebuild-hm` run `git add .` before rebuild — working tree must be clean or committed
- sv01 is accessed via Tailscale IP `100.96.100.1`, not hostname
- Portal service config is in sv01 secrets (`portal-config`), not in this repo directly
- `portal_backup_*.tar.gz` at repo root is a test artifact for Obtainium integration tests

## Background processes

- 長命プロセス（dev server・ビルド監視など）は `shell` ツールの background 実行を使う
- **opencode の再起動を跨いで残したい場合だけ** `systemd-run --user --collect --unit=<name>` で切り離す
  （HM switch と同じ理由：systemd の既定 KillMode=control-group で cgroup ごと殺されるため）
- 出力は `/home/syoch/.local/share/opencode/shell/<hash>/sh_*.out` に落ちる。`tail -f` で追える

## opencode ハーネスを編集するとき（プロンプトキャッシュ）

- AGENTS.md・skill の description・agent 定義・ツール定義は**プロンプトの先頭**。変えると次の step が全額再読になる
- 変更は**1 セッション 1 回にまとめる**。大きく育ったコンテキストの末尾でやらない
  （費用はコンテキスト長に比例：350k なら 350k、57k なら 57k）
- 計測プローブは**使い捨てセッション**で回す（履歴が要らないので prefix が小さい）

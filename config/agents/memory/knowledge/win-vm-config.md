# win-vm (Windows 11 VM) の構成と試験環境としての位置づけ

## TL;DR
`ssh win-vm` の実体は libvirt(system) の QEMU/KVM ゲスト **win11-2**（Windows 11 Pro 22631, host-passthrough, 8 vCPU / 4GB / 128GB qcow2）。到達は **Tailscale（<tailscale-ip>）が主**、`192.168.122.2`（virbr0）も予備で生きている。用途は **flhost.exe の A/B 検証（`C:\flrev`）**。試験環境向けの整理を適用済みで C: 空きは **20 → 52.9 GB**。**video/audio がドメイン XML で `none`** なので GUI は RDP、オーディオ検証は不可。スナップショットは UEFI+pflash のため**外部ディスクオンリー方式のみ**（内部形式は不可）。

## 実体（ホスト側）
- ドメイン名 `win11-2`、`virsh -c qemu:///system`、UUID は環境固有（<vm-uuid>）
- ディスク実体: `/mnt/usbssd/VirtualMachine/Images/win11-2.qcow2`（137GB 実サイズ、sata、qcow2）
  - `/mnt/usbssd` は NTFS-3G（fuseblk, reflink 不可）で 855G/890G 使用（残 36G, 96%）と逼迫。ゲストで消しても qcow2 は自動では縮まない（fstrim + `qemu-img convert` が要る）
- firmware: UEFI (edk2 secure-boot)、nvram は **raw 形式** `/var/lib/libvirt/qemu/nvram/win11-2_VARS.fd`
- TPM: swtpm 2.0、mem 4GB / vcpu 8、cpu `host-passthrough`、Hyper-V enlightenments 一式
- **video `none` / audio `none` / graphics・spice なし**、watchdog itco、memballoon virtio
- nic: `default`（virbr0）/ e1000e。**`Autostart: disable`**
- QEMU guest agent は VM 内で稼働するが XML に virtio-serial チャネルが無く `virsh` からは使えない

## ネットワーク
- `<tailscale-ip>/32`（Tailscale、`<vm-host>`）… **管理はこれを使う**（実値はローカルの Tailscale 設定を参照）
- `192.168.122.2/24`（virbr0 / GW 192.168.122.1、静的）… 予備。**起動直後は Tailscale より先にこれが応答する**ので、起動待ちはこちらで判定すると速い
- `192.168.29.50/24` は削除済み（別セグメントの迷子静的第2IP）
- DHCP 無効（全て手動設定）なので `virsh net-dhcp-leases` は空

## スナップショット運用（重要）
- **内部スナップショットは不可**: `error: internal snapshots of a VM with pflash based firmware require QCOW2 nvram format`（nvram が raw のため）
- **外部ディスクオンリー方式を使う**: `virsh snapshot-create-as win11-2 <name> "<desc>" --disk-only --atomic`
  - overlay は差分のみ。停止中なら数秒・200KB〜数十MB（129GB のコピーは起きない）
  - 復元: `virsh snapshot-revert win11-2 <name>`（VM 停止中に実行）
  - 差分を畳む: `virsh blockcommit win11-2 sdb --active --pivot --wait`
- ユーザーは `libvirtd` グループなので **sudo 不要**（dumpxml / snapshot / blockcommit すべて可）
- 操作スクリプトを `/tmp/opencode/winvm/win11-snapshot.sh` に用意（status/snap/revert/commit/shutdown/start）
- チェーン: `win11-2.qcow2`（素）← `base-2026-11-16`（掃除後）← `ssh-fast-2026-11-16`（ssh 高速化後・現行）
  - 途中状態: `slim-2026-11-16`（軽量化）→ `ms-trim-2026-11-16`（MS コンポーネント整理）→ `search-trim-2026-11-16`（検索無効化）。区切りで `commit` して畳むと良い
- **MS コンポーネントの削り方は `knowledge/windows-ms-component-trim`、英語化は `knowledge/windows-english-conversion`、検索は `knowledge/windows-start-search-trim`、ssh 遅延は `knowledge/windows-ssh-latency` が正本**
- 現在: **en-US（UI・システムロケール ACP=1252）**、日本語 IME/手書き/OCR/音声/TTS/JPフォント削除済み、検索無効化済み、**`DefaultShell=cmd.exe` + PowerShell ngen 適用で ssh 0.6 秒**

## 適用済みの整理（revert 付き）
- 迷子 IP `192.168.29.50` と関連ルートを削除
- NetBird 0.70 をアンインストール（サービス/ディレクトリ/Run キー/ProgramData すべて）
- サービスを Stopped/Disabled: `DiagTrack` `SysMain` `WSearch` `Spooler` `WpnService`（`WerSvc` は Atlas-OS の指針に従い Manual に戻した）
- `Windows.old`（31GB、うち ISOs 11GB）を削除
- `hiberfil.sys` 4GB を削除（`powercfg /h off` だけでは再起動まで解放されない → 所有権を取って `del /f /q`）。`HibernateEnabled=0`
- WinSxS を `StartComponentCleanup`（`ResetBase` は使わず更新ロールバックを残す）
- Defender 除外: path `C:\flrev`、process `flhost.exe;flrev.exe;FL64.exe;wine*`
- 退避: `C:\flrev\old-downloads\`（`tiny11.iso`, `Windows11.iso`, `RDPApps.reg`）
- 巻き戻し: `C:\flrev\host-tuning\revert-win11-2.ps1`（IP/サービス/Defender 除外を復元。NetBird と Windows.old は復元不可）

## 軽量化の限界（実測）
- **Appx スタブ削除は効果なし**: Bing/Xbox/People 系は合計 20MB 未満。Xbox 系は他アプリの依存になるので触らない
- **WinSxS の残り 2.15GB は `ResetBase` でしか回収できない**（更新のアンロールバック不可になるため安全方針では見送り）
- `AppData` の実サイズは約 5.5GB（`Application Data`/`Local Settings` が自己参照ジャンクションで、素朴な再帰計測だと 19GB に水増しされる）
- 最大の削減候補は **Visual Studio 18 Community 6.2GB + Windows SDK/Kits 2.1GB**（flhost は NixOS 側の mingw クロスでビルドするため VM には不要。ただし VM 内でデバッグするなら残す）

## 運用上の落とし穴（実測）
- **`Windows.old` の削除に `takeown /R`・`icacls /T` を使わない**。自己参照ジャンクションで無限ループする。**`cmd /c rd /s /q`** は辿らないので 25 秒で完了
- **PowerShell スクリプトに非 ASCII（`イーサネット` 等）を書かない**。scp + `-File` で文字化けしてパースエラーになる。アダプタは `ifIndex` / `InterfaceDescription` で照合する
- **`ssh win-vm '<command "quotes">'` は壊れる**。スクリプトを scp して `-File` で実行する
- 長時間処理はセッション切断で死ぬ。`Start-Process -WindowStyle Hidden -File <script>` でデタッチし、ログで進捗を見る
- VM 停止→起動の直後は Tailscale が未接続（relay 経由で数十秒〜）。**`192.168.122.2` で SSH 待ち受けを判定**する

## 判断基準
- 接続は Tailscale（`ssh win-vm`）優先、起動直後は 192.168.122.2
- 変更前に `win11-snapshot.sh snap <name>`、区切りで `commit`
- ホストは 14GB 中 12GB 使用で余裕がない。VM の 4GB を常時動かすとホストが苦しい
- オーディオ（PipeASIO/ASIO 系）を VM で検証するには、まずドメイン XML に video/audio を足す必要がある

# Hagistack for Rocky Linux 10.3

[English](README.md) | 日本語

[← Hagistack の概要](../README.ja.md)

> **OpenStack の RPM の入手方法**
> Rocky Linux には OpenStack が含まれず、EL10 向けの OpenStack 2026.1 はどこからも公開されていません。
> そこで `hagistack` 自身が 2026.1 の RPM を用意します。方法は `--rpm-source` で選ぶ 4 つです
> （「[RPM の入手方法](#rpm-の入手方法)」を参照）。
> 固定された公開リリースのダウンロード（`github`、既定）、**このホスト上でのソースビルド**（`build`）、
> コントローラの RPM の再利用（`bundle`）、手元のリポジトリの利用（`--repo-url`）です。
> 利用者が RPM をビルドしたり DNF リポジトリを手で作ったりする必要はありません。
>
> **現状：** このディレクトリは OpenStack 2026.1（Gazpacho）の **Rocky Linux 10.3** 対応で、リリース `rocky10.3-rpms-2026.1` です（独自パッケージ定義 117 個、バイナリ RPM 257 個 / SRPM 119 個、RPM セット identity `95fdfe6b…`）。`rpm-release.lock` がこのリリースを SHA-256 で固定します（「[リリースの完全性](#リリースの完全性gpg-署名なし)」参照）。10.2 版と同じく、Hagistack 独自の RPM には **GPG 署名がありません**。公開済みの Rocky Linux 10.2（`rocky10.2-rpms-2026.1`）の環境は、明示的な `upgrade` コマンドで保守時間を設けて移行できます（無停止移行は提供しません）。前回リリースは `rocky10.2/` にそのまま保全しており、`rocky10.3` はセキュリティ是正（上流ポイントリリースとバックポート）を追加します。使い捨て Rocky Linux 10.3 KVM VM での受入は非公開のレビューパックに記録しています。

## 概要

`hagistack` は 1 本の Bash スクリプトです。
リリース版の 2026.1 tarball からビルドした RPM を使い、
Rocky Linux 10.3 に OpenStack 2026.1（Gazpacho）を導入します。対応する構成は 4 つです。

- **`all-in-one`**：コントロールプレーン全体とコンピュートサービスを、1 台のホストにまとめて導入します。
- **`controller`**：コントロールプレーンだけを導入します。ハイパーバイザは入りません。
- **`compute-add --local`**：あとからそのコントローラにハイパーバイザを追加し、all-in-one と同等にします。コントローラの再設定は行いません。
- **`compute-add --controller-ip IP`**：別のホストで実行し、リモートのコンピュートノードを追加します。台数分繰り返します。

導入されるものは次のとおりです。

- **サービス：** Keystone、Glance、Placement、Nova（cells v2）、Neutron（ML2/OVN）
- **基盤：** Open vSwitch と OVN、MariaDB、RabbitMQ、memcached
- **ダッシュボード：** Horizon
- **初期リソース：** 最初のゲストがすぐに使える最小限のリソース

## 必要条件

**ホスト**

- **OS：** Rocky Linux 10.3
  - Rocky Linux 10.2 や他の Rocky 10 マイナーはこのツリーでは拒否します。前回リリースは `rocky10.2/` を、または先に OS を 10.3 に更新してください。
  - 10.3 の他の EL10 系（RHEL、AlmaLinux、CentOS 10）では警告を出して処理を続けますが、**検証していません**。
  - それ以外は拒否します。
- **アーキテクチャ：** x86_64 のみ。それ以外は拒否します。
- **権限：** `sudo` による root 権限
- **init システム：** systemd
- **メモリ：** all-in-one では 8 GB 以上。約 7 GB 未満だと preflight が警告します。
- **ディスク：** `/` に 20 GB 以上の空き。検証に使った all-in-one ノードは 60 GB でした。
- **仮想化：** `/dev/kvm` が読めれば `virt_type=kvm` になります。
  読めない場合は `qemu` のソフトウェアエミュレーションに切り替えます（10〜50 倍遅くなります）。
- **SELinux：同梱の限定的な `openstack-selinux` ポリシーを使って Enforcing で運用します。**
  - RPM セットには Hagistack 独自の MIT ライセンスの `openstack-selinux`
    パッケージ（CIL モジュール `os-hagistack`、ソースは `selinux/`）が含まれ、
    OpenStack サービスの起動前に導入されます。
  - `phase_selinux` は広い `httpd_can_network_connect` ブール値をオフのまま
    維持し（`setsebool -P httpd_can_network_connect off` を実行して確認）、代わりに
    `os-hagistack` の明示的なポート別ルールを使います。既存の WSGI 専用キャッシュ
    （`/var/lib/<service>/.cache`）を `hagistack_wsgi_cache_t` に、OVS/OVN/Neutron の
    ファイルを所定のラベルに再ラベルし、`os-hagistack` がロードされたことを検証し、
    Enforcing 開始時刻のマーカー（`/var/lib/hagistack/state/selinux-enforcing-since`）
    を記録します。続いて実行時モードを Enforcing にします（必要なら `setenforce 1` を
    実行し `getenforce` で確認）し、再起動後も維持されるよう `/etc/selinux/config` に
    `SELINUX=enforcing` を書き込みます。RabbitMQ はバージョン付き
    `rabbitmq_exec_t` スクリプトを指す systemd drop-in で `rabbitmq_t` に、
    OVN は `openvswitch_t` に、Neutron 2026.1 の 4 エントリポイントは `neutron_t` に
    入ります。
  - SELinux が `Disabled` の場合は報告するだけで変更しません。`Disabled` は検証した構成ではありません。
  - 同梱の `openstack-selinux` が本当に存在しない、またはモジュールがロードできない場合だけ、
    警告を大きく出して Permissive にフォールバックします。これは本番構成ではなく、
    検証・サポート対象は同梱ポリシーによる Enforcing です。
- **2026.1 の RPM：** 事前準備は不要です。`hagistack` がダウンロード・ビルド・展開します（「[RPM の入手方法](#rpm-の入手方法)」）。
  `--rpm-source build` には追加で約 30 GB のディスク、ビルド入力へのインターネット接続、数時間が必要です。
- **GitHub へのインターネット接続**（既定の `github` の場合）。リリースの asset（約 108 MB）を
  `https://github.com/hagix9/hagistack/releases/download/` からダウンロードします。`github` を使う各ノードが一度ダウンロードし、再実行では再利用します。
- **依存リポジトリのためのインターネット接続。** Hagistack は次のものを追加します。
  - EPEL 10（あわせて CRB を有効にします）
  - Open vSwitch と OVN のための CentOS Stream 10 NFV SIG のミラー（gpgcheck=1、repo_gpgcheck=1、SHA-256 固定の NFV GPG 鍵）
  - `external-deps.lock` で固定したローカルリポジトリ: 上流公開・OpenPGP 署名済みの
    RabbitMQ 4.4.2 と Erlang/OTP 29.2 の 2 RPM のみ（SHA-256 と固定鍵で検証、`gpgcheck=1`）。
    固定 URL から取得し、dnf が使う前に検証します。旧 68 個の未署名 RDO Python 依存は
    廃止しました。45 個の独自パッケージ（Python 26・XStatic 19）が旧 RDO と同じバイナリ名で
    置き換え（epoch 1、Kombu は release 2）、19 個の統合 XStatic パッケージが旧 22 個の
    分割 XStatic/フォントパッケージを obsoletes とし、`dibbler-client` は不要になったため
    除去しました。可変の RDO リモートリポジトリ
    （deps/latest、build-deps、rabbitmq）は**ノードで有効にしません**。EOL の旧
    RabbitMQ 3.13.7 / Erlang 26.2.5 クロージャは拒否します（旧 10.2 環境からの段階移行では
    `rabbitmq-staged-upgrade.lock` の上流署名済み中間版 RabbitMQ 4.2.8 / Erlang 27.3.4.21 を
    検証して使用します）。
  - 最初のゲストイメージのための `download.cirros-cloud.net`（`--image-file` を指定した場合は不要）
  RDO build-deps は使い捨てビルドコンテナ内だけで使い、導入済みノードには置きません。

**ネットワーク**

- **管理 IP。** サービスや他のノードが使うアドレスです。
  既定では、`8.8.8.8` への経路の送信元アドレスを使います。`--mgmt-ip` で上書きできます。
- **provider NIC（`--ext-nic`）。** ホストに実在するインターフェースが必要です。
  Hagistack はこの NIC を **provider ブリッジに接続しません**（「[既知の制約](#既知の制約)」を参照）。
- **provider ネットワークの値：** CIDR、その中のゲートウェイ、その中の Floating IP の範囲
- **ホスト名。** 各ノードに**互いに異なる短いホスト名**が必要です。
  Nova のホスト名と OVN のシャーシ名はどちらも短いホスト名に設定され、
  ポートを割り当てるには両者が一致している必要があります。

**2 台目のノード**

- Rocky Linux 10.3 x86_64 で、コントローラと**同じ RPM セット**を使うこと（`compute-add` が確認し、異なれば停止します）。
- コントローラの管理 IP に、次の TCP ポートで到達できること。
  - 5000（Keystone）
  - 9292（Glance）
  - 8778（Placement）
  - 9696（Neutron API）
  - 8775（Nova metadata。ノードの metadata agent が使います）
  - 5672（RabbitMQ）
  - 6642（OVN southbound）
  - 11211（memcached）
- ノード間の Geneve トンネルは **UDP 6081** を双方向に使います。このポートは確認しません。
- Hagistack はホストファイアウォールを設定しません。
  `firewalld` が有効な場合（一部のクラウドの Rocky Linux イメージでは有効です）は、ポートを自分で開けてください。例：

  ```sh
  # コントローラで
  sudo firewall-cmd --permanent --add-port={5000,9292,8778,9696,8775,5672,6642,11211}/tcp --add-port=6081/udp
  # 各コンピュートノードで
  sudo firewall-cmd --permanent --add-port=6081/udp
  # 両方で
  sudo firewall-cmd --reload
  ```

  可能なら、接続元を管理ネットワークに限定してください。
- **すべてのノードの管理インターフェースが同じ MTU であること。**
  Neutron はテナントネットワークの MTU をコントローラの値（Hagistack が設定する `global_physnet_mtu`）から決めます。
  MTU の小さいノードがあると、トンネル内で最大長のゲストパケットが落ちます。
  ネットワークの MTU は作成時の値のままで、後の変更は新しいネットワークにだけ適用されます。
- すべてのノードで**時刻が同期していること**（chronyd などの NTP クライアント）。

## インストールの流れ

```text
                         hagistack（各ノードで同じ 1 本のスクリプト）
                         ─────────────────────────────────────
 --rpm-source github ─┐
 --rpm-source build  ─┼─▶ /var/lib/hagistack の検証済み RPM セット ─▶ file:// リポジトリ
 --rpm-source bundle ─┤                                                (priority=1)
 --repo-url URL      ─┘─────────────────────────────────────────▶ あなたのリポジトリ
                                                                       │
                     all-in-one │ controller │ compute-add ◀── dnf install
```

**OpenStack のパッケージは、すべて 2026.1 の RPM セットから入ります。**
そのリポジトリは `priority=1` で登録します。
RDO の OpenStack コンポーネントリポジトリ（`delorean-component-*`）はトランクのスナップショットを含むため、
Hagistack はノードに追加しません。有効になっている場合は警告を出します。

旧 68 個の未署名 RDO Python 依存は廃止しました（P3-D2）。`dibbler-client` は不要な依存として除去し、旧 22 個の分割 XStatic/フォントパッケージは統合 XStatic パッケージが obsoletes としてアップグレード時に除去します。残る 45 個の本体パッケージ（Python モジュール 26・XStatic 19）は旧 RDO と同じバイナリ名・epoch 1（Kombu は release 2）で Hagistack 自身が固定した上流/PyPI ソースからビルドして 2026.1 RPM セットに含めます（一覧とライセンスは `THIRD_PARTY_NOTICES.md`）。`external-deps.lock` に残るのは上流署名済み `rabbitmq-official` 1 個と `erlang-official` 1 個だけで、`phase_repos` は署名・SHA-256 を検証して 1 つのローカル file:// リポジトリ（`gpgcheck=1`）に配置します。可変の RDO リモートリポジトリは有効にしません。Rocky/EPEL のパッケージは署名済みの配布リポジトリ（gpgcheck=1）を使います。旧 EOL の RDO RabbitMQ 3.13.7 / Erlang 26.2.5（19 RPM）は除去し、ノードに残っている場合はフェイルクローズします。旧 10.2 環境からの段階移行では、`rabbitmq-staged-upgrade.lock` に固定した上流署名済みの中間版 RabbitMQ 4.2.8 と Erlang 27.3.4.21 を検証して使い、4.4.2 / OTP 29.2 へ二段階で移行します。

Open vSwitch は、固定した上流 tarball と `ovs/ovs-candidate.manifest` の 3 パッチから独自 `openvswitch3.5` 3.5.5 をビルドして同じ検証済み RPM セットに含めます。NFV リポジトリは `openvswitch3.5*` を除外し、署名済みの OVN `ovn26.03-26.03.3-109.el10s`（26.03.1 の修正を含む）だけに使用します。OpenStack サービスは oslo.messaging の quorum キューと stream fanout（`rabbit_quorum_queue`、`rabbit_transient_quorum_queue`、`rabbit_stream_fanout`、安定したキュー名）を使うため、RabbitMQ 4.4 は非推奨の `transient_nonexcl_queues` 許可設定なしで動作します。固定成果物や未検証の上流署名パッケージの逸脱はフェイルクローズします。

## RPM の入手方法

| `--rpm-source` | 用途 | 動作 |
|---|---|---|
| `github`（既定） | 通常のインストール | `rpm-release.lock` が指すリリースアセットをダウンロードし、そのファイルに固定された SHA-256・サイズ・RPM セット識別子で検証 |
| `build` | ソースからのビルド | このホスト上の使い捨て Rocky 10.3 コンテナで、Hagistack 独自のパッケージ定義（`packaging/`）から RPM をビルドし、結果を検証 |
| `bundle` | ソースビルドしたコントローラに追加するコンピュートノード | `hagistack rpm-bundle` で作った tarball を、コントローラの RPM セット識別子で検証 |
| `repo-url` | 既存のリポジトリ | 従来どおり `--repo-url` を使う。このモードでは Hagistack は何も検証しない |

共通の規則：

- **勝手に切り替えません。** ダウンロードに失敗してもビルドは始めず、ビルドに失敗してもダウンロードはせず、「最新版」にも切り替えません。
- **使う前に検証します。** 各 RPM が一覧（`RPM-SHA256SUMS`）と一致すること、セット識別子（一覧の SHA-256）が期待値と一致すること、
  リポジトリのメタデータがファイルと一致すること、各 RPM の `rpm -K` が通ることを確認します。
- **再実行では再利用します。** 検証済みセットは再確認したうえで再利用し、二重にダウンロードやビルドはしません。
  検証に通らなくなったキャッシュは削除せず退避し、`github` なら取り直します。
- **1 つのクラウドに 1 つのセット。** 各ノードはセットを記録します。異なるセットでの再実行は何もインストールせずに停止し、
  コンピュートノードはコントローラと異なるセットなら停止します。

**`github` で何を信頼するか。** ダウンロードの横に置かれたチェックサムは、ダウンロードを差し替えられる者なら一緒に差し替えられるため、何も証明しません。
信頼の起点は**この Git チェックアウトの** `rpm-release.lock` です。アセットの SHA-256 とサイズ、中の RPM セット識別子、
ビルド元の `gazpacho.manifest` を固定しています。RPM 自体には GPG 署名はありません。公開 lock では固定されたセットだけを受け入れます（「[リリースの完全性](#リリースの完全性gpg-署名なし)」参照）。

**`build`：ソースからビルドする**

```sh
sudo ./hagistack all-in-one --rpm-source build   # ほかの設定もあわせて指定
# 先に RPM だけ用意し、あとで再ビルドなしにインストールすることもできます
sudo ./hagistack rpm-prepare --rpm-source build
```

- 別マシンは不要です。ビルドはコンテナ（`quay.io/rockylinux/rockylinux:10.3`、digest で固定）で行うため、
  ビルド依存パッケージや RDO のトランクリポジトリがホストに入ることはありません。`podman` がなければ導入します。
- 数時間かかります。進捗：`/var/lib/hagistack/rpm-build/<id>/out/logs/pass1.log`
- `packaging/build-own.sh` は、必要なパッケージがビルドできた後に、その定義をもう一度ビルドします。2 回目のパスは、それでも残ったビルド依存の失敗に対してだけ実行します。
- 結果は `/var/lib/hagistack/rpm-build/<id>/` に残ります。`<id>` はビルド入力の識別子で、同じ入力は再ビルドしません。

**`bundle`：コントローラの RPM をコンピュートノードで再利用する**

```sh
# コントローラで
sudo ./hagistack rpm-bundle --output /root/hagistack-rpms.tar
# ファイルをノードにコピーし、ノードで
sudo ./hagistack compute-add --controller-ip 10.0.0.10 \
    --rpm-source bundle --rpm-bundle /root/hagistack-rpms.tar
```

期待する識別子はコントローラの `compute-secrets` ファイルから読むため、コントローラのセットでない bundle は拒否します。

## RPM リポジトリのビルド

通常は自分で実行する必要はありません。`--rpm-source build` がコンテナ内で RPM をビルドします。

**現在の方式：Hagistack 独自のパッケージ定義。** 既定では `packaging/` を使います。
`packaging/genspec.py` が `packaging/defs/` の定義から spec を作り、`packaging/build-own.sh` がビルドします。
RDO の spec ファイルやその他のパッケージング用ファイルは使いません（117 定義: OpenStack 2026.1 の 69 + P3-D2 で旧 RDO 依存を置き換えた 45 + P3-E の python-cffi 2.0.0 / python-cryptography 50.0.1 / python-pyOpenSSL 26.5.1 セキュリティ再構築 3）。P3-E では EPEL 26.3.0 が cryptography<50 を要求して 50.0.1 と衝突するため python-pyOpenSSL 26.5.1 を追加し、cffi の debuginfo/debugsource サブパッケージを抑止し（cffi の `changes` 宣言を自動生成 debug サブパッケージの notice に反映できないため）、glance_store 5.4.1-3 の緩和パッチ 0002（CVE-2026-51773 ホスト検査）を固定し、Neutron パッケージ unit の `XDG_CACHE_HOME=/var/lib/neutron/.cache` で rootwrap/privsep ヘルパーを専用キャッシュに置いています。`build-in-container.sh` は固定した上流 tarball とパッチから独自 Open vSwitch 3.5.5 RPM もビルドし、`selinux/` から独自の限定的な `openstack-selinux` ポリシー RPM もビルドします。詳しくは `packaging/README.md`、`ovs/README.md`、`selinux/README.md` を参照してください。

**旧方式：RDO distgit（`build-rpms.sh`）。** この節の以下は、RDO distgit のパッケージングからビルドする `build-rpms.sh` の説明です。
これは旧方式で、rc4 までのリリース候補はこの方式でビルドしました。独自定義でビルドしたセットが受け入れられるまで残しています。
`hagistack --rpm-source build` はこの方式を使いません。`build-in-container.sh` は、環境変数 `HAGISTACK_PACKAGING=rdo` が設定されているときだけこの方式を使います。
以下は、保守担当者向けと、別マシンでビルドする場合のための説明です。

`build-rpms.sh` は、`gazpacho.manifest` に記載されたパッケージをビルドします。

- keystone 29.1.0、glance 32.0.0、placement 15.0.0、neutron 28.0.2、nova 33.0.2、horizon 25.7.3
- これらが必要とする OpenStack のライブラリとクライアント（2026.1 のバージョン）
- Horizon が必要とし、EL10 に含まれていない静的アセットやユーティリティのパッケージ 10 個

**実行する場所。** **使い捨ての Rocky Linux 10.3 x86_64 の VM かコンテナ**で実行してください。
OpenStack ノードでは実行しないでください。root 権限で次のことを行います。

- ビルド依存パッケージの導入（`sudo dnf builddep`）
- `/etc/yum.repos.d/hagistack-gazpacho.repo` の書き込み
- RDO のリポジトリファイルがあれば、そこへの `exclude=` 行の追加

記録に残っているビルドは、標準の Rocky Linux 10.3 イメージを使った GCE の `n2-standard-4` 上で行いました。

**ビルド環境の準備：**

- `sudo` を使えるユーザー
- `git`、`curl`、`rpm-build`、`rpmdevtools`、`createrepo_c`
- `dnf builddep` がビルド依存を解決できるリポジトリ

`build-rpms.sh` は、ビルド環境のリポジトリを**設定しません**。
記録に残っているビルドでは、ビルド依存の取得に Rocky の BaseOS/AppStream/CRB、EPEL 10、
RDO の EL10 用リポジトリファイル（`delorean.repo`、`delorean-deps.repo`）を使いました。

**実行方法：**

```sh
git clone https://github.com/hagix9/hagistack.git
cd hagistack/rocky10.3
./build-rpms.sh --nocheck                 # gazpacho.manifest の全パッケージ
./build-rpms.sh --nocheck keystone        # または、指定したパッケージだけ
```

**ビルド前に検証すること。** どれか 1 つでも一致しなければ、**ビルドを止めます**。
「最新版」で代用することはありません。

- 各 distgit を、manifest に記載したコミットでチェックアウトし、チェックアウト後にコミットを照合します。
- OpenStack の各 tarball が、SHA-256 ダイジェストと一致することを確認します。
- spec の `%prep` が、manifest に記載した OpenStack リリース鍵で tarball の GPG 署名を検証します。
- Horizon 用の PyPI からの入力 10 個には**署名がありません**。SHA-256 だけで固定しています。
- RDO のパッケージング用テキストは**このリポジトリの現在のツリーに同梱しません**（過去のコミットには残っています）。固定した distgit コミットから取得します。
  RDO の master の spec がリリース版 tarball と合わない箇所には、Hagistack が書いたルール（`spec-adapt/`）を適用します。
  適用対象のファイルと結果の SHA-256 は manifest（`SPEC` 行）に固定し、ビルドのたびに検証します（distgit のそれ以外のファイルはコミットで固定）。
  レビュー済みでない入力、すでに適用済みの入力、合わないルールがあればビルドを止め、黙って飛ばすことはありません。
  詳しくは `spec-adapt/RATIONALE.md` を参照してください。
  `spec-templates/` には、PyPI パッケージ用のテンプレートが 1 つ入っています。
- Neutron だけは「リリース版 tarball をそのまま使う」の例外です。
  2026.1 のどのリリースにも入っていない上流の Neutron コミット `83f1d830` と `91abb5e7` の 2 つも適用します。
  これらは、OVN メンテナンスワーカーがデータベースのロックを持たないまま動き続けることがある競合を修正します。
  現在のツリーにある第三者のソースファイルはこの 2 つの patch だけです。Apache-2.0 で、
  ライセンス全文と通知とともに `third-party/neutron/` に置き、SHA-256（`PATCH` 行）で固定しています。
  そのため Neutron の RPM はリリース `2`（`28.0.2-2`）です。
  修正は `tests-neutron-maintenance-lock.py` で確認します。
- PyPI の sdist のうち 5 つ（jQuery、jQuery Migrate、quicksearch、TableSorter、jQuery UI）にはライセンスファイルがありません。
  上流のライセンス本文を `third-party/licenses/` に置き（詳細は同じディレクトリの `NOTICE.md`）、SHA-256（`LICENSE` 行）で固定して、
  それらの RPM に `%license` として入れます。
- `openstack-dashboard` には、ビルド時の `collectstatic` が作る XStatic ライブラリの写しと、それを圧縮したバンドルを入れません
  （spec-adapt のルール `horizon`）。httpd の drop-in が、httpd の起動前に、導入済みの XStatic パッケージから両方を作り直します（以前から同じ動作です）。
  リリース候補を作るスクリプトは、この 2 点をビルド済みの RPM で確認し、`THIRD_PARTY_NOTICES.md` を候補に含めます。

**成果物。**

| 内容 | 場所 |
|---|---|
| RPM とリポジトリのメタデータ（`createrepo_c`） | `~/rpmbuild/RPMS/`。`REPO_PUBLISH_DIR` で別のディレクトリに公開できます（既存のリポジトリにパッケージを追加する場合など） |
| ビルドログ | `~/epoxy-build/logs/`。基準のディレクトリは `WORK` で変えられます |
| ビルド環境のロック（ビルド環境にあるすべての RPM の一覧） | `~/epoxy-build/build-env.lock` |

どれか 1 つでもパッケージのビルドに失敗すると、スクリプトは非ゼロで終了します。
`--publish` はリポジトリ作成の手順だけを、`--lock` はロックファイルだけを作り直します。

**`%check` の状況。**

- `--nocheck` は各パッケージのテストスイートを省略します。
  **検証に使った x86_64 の RPM は `--nocheck` でビルドしたので、`%check` は一度も実行していません。**
- `--nocheck` を付けなければテストスイートを実行します。
  非常に大きなものもあります（os-ken は約 121,000 件、neutron は約 21,000 件）。

`epoxy.manifest` と `build-keystone-epoxy.sh` は、以前の 2025.1 ビルドの記録で、現在は使いません。
`build-rpms.sh --manifest epoxy.manifest` は、`spec-adapt/` に 2026.1 用のルールがあるパッケージでは止まります。
そのルールは 2025.1 の spec には適用できないためです。
`probe-repos.sh` は、公開されている EL10 向け OpenStack リポジトリを読み取り専用で調べ直すツールです。
そのメッセージが参照しているのはこの README の旧版の節で、旧版は Git の履歴にあります。

## 自分のリポジトリを使う（`--repo-url`）

`--repo-url` の値は、各ノードの `/etc/yum.repos.d/hagistack-gazpacho.repo` の `baseurl` になります。
ノードはそこから `openstack-keystone` を解決できなければならず、インストーラは先に進む前にそれを確認します。
使える形式は 2 つです。

- **ローカルのディレクトリ。** 公開したディレクトリを `repodata/` ごと各ノードにコピーし、
  file URL として指定します。

  ```sh
  # ビルド用 VM で
  rsync -a ~/rpmbuild/RPMS/ NODE:/opt/hagistack-repo/
  # ノードで
  --repo-url file:///opt/hagistack-repo
  ```

- **HTTP(S) サーバ。** ディレクトリを配信し、その URL を指定します。
  `--repo-url https://repo.example.internal/hagistack-gazpacho/`

独自ビルドのリポジトリ（`hagistack-gazpacho`。固定セットの検証済みローカルコピー）は、Hagistack 独自の RPM に GPG 署名がないため `gpgcheck=0` です。使用前に SHA-256 で検証します（「[リリースの完全性](#リリースの完全性gpg-署名なし)」参照）。`gpgcheck=0` はこのリポジトリだけです。上流署名済み
RabbitMQ 4.4.2 / Erlang 29.2 を収めた固定のローカルサードパーティリポジトリは
`gpgcheck=1` と固定した上流鍵を使います（ローカル repodata はノードで生成するため
`repo_gpgcheck=0` ですが、RPM 署名・SHA-256 固定・署名鍵 fingerprint を強制します）。
NFV SIG リポジトリは `gpgcheck=1`・`repo_gpgcheck=1` で、Rocky Linux と EPEL もそれぞれの署名検証を維持します。`--repo-url` の
リポジトリの完全性は、どうコピーまたは配信するかにかかっています（published
チャネルでは `--repo-url` 自体を拒否します）。

## リリースの完全性（GPG 署名なし）

**Owner 決定（2026-12-21）：** `rocky10.3-rpms-2026.1` は 10.2 版と同じく Hagistack 独自の GPG 署名を使いません。完全性は、コミット済みの lock が固定する SHA-256 で検証します。

- `rpm-release.lock`（`LOCK_STATUS=published`、`RPM_SIGNATURE_POLICY=digest-pinned`）は、アセットの SHA-256 とサイズ、RPM セット identity（`RPM_SET_SHA256`。`RPM-SHA256SUMS` の SHA-256）、ビルド元の `gazpacho.manifest` を固定します。`SRPM_ASSET_SHA256` はソース RPM アセットを固定します（インストーラはソース RPM をダウンロードしないため、`sha256sum` で手動確認します）。
- この lock では、RPM の入手方法（`github`、`bundle`、`build`）にかかわらず、インストーラは**固定されたセットだけ**を受け入れます。全 RPM が `RPM-SHA256SUMS` に一致すること（欠落・余剰・改変・重複・シンボリックリンクは拒否）、リポジトリメタデータがファイルと一致すること、各 RPM の `rpm -K --nosignature` が通ることを確認し、どれかに失敗すればインストール前に停止します。`--repo-url` は拒否します。
- `upgrade` 中に限り、`UPGRADE_ALLOWED_TRANSITIONS` に移行元として登録した公開済み 10.2 セット（`0b61c809…` → `95fdfe6b…`）も受け入れます。
- ダウンロードと同じ場所の `SHA256SUMS` は参考情報です。SHA-256 はファイルが lock の示すものと同一であることを示しますが、それだけでは配布元の真正性を証明しません。真正性は、正規のリポジトリのリリース tag から lock を取得することに依存します。
- 上流の署名検証は変わりません。Rocky Linux、EPEL、CentOS NFV SIG、上流 RabbitMQ/Erlang の RPM はそれぞれの GPG 鍵で検証し、`gpgcheck=0` は検証済みローカルの `hagistack-gazpacho` だけです。

`make-rpm-release.sh --digest-pinned` がこの lock を作ります。全 RPM がヘッダー digest に合格し、署名がなく、repodata に `repomd.xml.asc` がないことを必須とします。

**任意の署名機能（このリリースでは使いません）。** GPG 署名付きリリース用の道具は残しています。`sign-rpm-set.sh` は未署名セットのコピーに署名し（RPM、SRPM、`repomd.xml.asc`）、`rpm_sigcheck.py` は `rpm-signing-keys` の承認鍵（空。本番鍵は存在しません）で検証し、`--digest-pinned` なしの `make-rpm-release.sh` は署名済みセットだけを受理して `RPM_SIGNATURE_POLICY=signed` を書きます。このチャネルでは署名と `repo_gpgcheck=1` を強制し、`HAGISTACK_REQUIRE_RPM_SIGNATURES=0` を拒否します。署名すると全 RPM ファイルとセット identity が変わるため、署名済みリリースには別の移行ペアが必要です。テスト（`tests/test-rpm-signature-real.sh`）は一時鍵だけを使います。

## 設定

設定値は **コマンドライン** か **設定ファイル** で与えます。コマンドラインが優先します。

- **設定ファイル。** `--env-file` で指定したファイルを使います。
  指定がなければ、次のうち最初に見つかったものを使います。
  1. `./hagistack.env`
  2. スクリプトと同じディレクトリの `hagistack.env`
  3. `/etc/hagistack/hagistack.env`
- **ファイルの形式** は Ubuntu と同じです。解析するだけで、実行しません。
  書けるのは、空行、`#` で始まるコメント、下の表にあるキーの `KEY=VALUE` 行だけです。
  値に使える文字は、英字、数字と `. _ - : / @ + =` だけです。
- **設定ファイルにパスワードは書かないでください。**
- **Rocky 用スクリプトは環境変数を読みません。** オプションかファイルを使ってください。

| オプション | キー | 必須 | 既定値 |
|---|---|---|---|
| `--rpm-source SRC` | `RPM_SOURCE` | | `github`。`--repo-url` があれば `repo-url`。導入済みホストでは記録済みの方式 |
| `--repo-url URL` | `REPO_URL` | `--rpm-source repo-url` のとき | —（`http(s)://…` または `file:///…`） |
| `--rpm-bundle PATH` | `RPM_BUNDLE` | `--rpm-source bundle` のとき | — |
| `--rpm-set-sha256 HEX` | `RPM_SET_EXPECTED` | | `compute-add` では compute-secrets から読む |
| `--rpm-lock-file PATH` | `RPM_LOCK_FILE` | | `rocky10.3/rpm-release.lock`（公開リリースの lock。別の lock はミラーの試験用） |
| `--build-image REF@sha256:…` | `BUILD_IMAGE` | | 固定済みの Rocky 10.3 イメージ |
| `--ext-nic NAME` | `EXT_NIC` | all-in-one、controller | — |
| `--provider-cidr CIDR` | `PROVIDER_CIDR` | all-in-one、controller | — |
| `--provider-gateway IP` | `PROVIDER_GATEWAY` | all-in-one、controller | — |
| `--floating-start IP` | `FLOATING_START` | all-in-one、controller | — |
| `--floating-end IP` | `FLOATING_END` | all-in-one、controller | — |
| `--tenant-cidr CIDR` | `TENANT_CIDR` | | `10.10.10.0/24` |
| `--dns-server IP` | `DNS_SERVER` | | provider のゲートウェイ |
| `--provider-physnet NAME` | `PROVIDER_PHYSNET` | | `physnet1` |
| `--provider-bridge NAME` | `PROVIDER_BRIDGE` | | `br-ex` |
| `--image-name NAME` | `IMAGE_NAME` | | `cirros-0.6.3-x86_64` |
| `--image-url URL` | `IMAGE_URL` | | CirrOS 0.6.3 のダウンロード URL |
| `--image-sha256 HEX` | `IMAGE_SHA256` | URL を変更したら必ず指定 | CirrOS が公開しているダイジェスト |
| `--image-file PATH` | `IMAGE_FILE` | | —（ダウンロードせず、ローカルのファイルを使います） |
| `--controller-ip IP` | `CONTROLLER_IP` | リモートの compute-add | — |
| `--local` | — | | このコントローラにハイパーバイザを追加（compute-add のみ） |
| `--mgmt-ip IP` | `MGMT_IP` | | 自動検出 |
| `--virt-type kvm\|qemu` | `VIRT_TYPE` | | `/dev/kvm` から自動判定 |
| `--region-name NAME` | `REGION_NAME` | | `RegionOne` |
| `--horizon-allowed-hosts LIST` | `HORIZON_ALLOWED_HOSTS` | | 管理 IP、短いホスト名、localhost、ループバック |
| `--horizon-https yes\|no` | `HORIZON_HTTPS` | | `no`（HTTPS リバースプロキシ配下では `yes`） |

`--provider-physnet` と `--provider-bridge` は、`--help` の一覧には出ませんが使えます。

`hagistack.env` の例です（値は仮のものです）。

```sh
# RPM_SOURCE の既定は github（公開リリース）。ほかに build、bundle、repo-url
EXT_NIC=eth1
PROVIDER_CIDR=192.0.2.0/24
PROVIDER_GATEWAY=192.0.2.1
FLOATING_START=192.0.2.100
FLOATING_END=192.0.2.200
```

## preflight チェック

```sh
cd hagistack/rocky10.3
sudo ./hagistack all-in-one --check \
    --ext-nic eth1 --provider-cidr 192.0.2.0/24 --provider-gateway 192.0.2.1 \
    --floating-start 192.0.2.100 --floating-end 192.0.2.200
```

`--check` は preflight だけを実行し、**何も変更しません**。確認する内容は次のとおりです。

- OS とアーキテクチャ
- 管理 IP
- provider NIC が存在すること
- provider のアドレス（ゲートウェイと Floating IP の範囲が CIDR 内にあること）
- テナントの CIDR、DNS サーバ、リージョン
- `virt_type`
- RPM 入手方法の設定と、このホストの記録済みの役割でこのコマンドを実行してよいか
- ディスクとメモリ

最後に、最終的な各設定値とその出どころを表示します。

`--check` では次のことは**確認しません**。インストーラがその段階に達したときに確認します。

- RPM セットをダウンロード・ビルド・展開できるかどうか（RPM 入手の phase で実施）
- `--repo-url` が使えるかどうか（リポジトリの phase で確認）
- `compute-add` の場合、コントローラのポートに到達できるかどうか（コンピュート用 preflight で確認）

## all-in-one のインストール

```sh
sudo ./hagistack all-in-one                      # ほかの設定もあわせて指定。RPM は公開リリースから
# 代わりにこのホストで RPM をビルドする場合（数時間）
sudo ./hagistack all-in-one --rpm-source build   # ほかの設定もあわせて指定
```

phase は次の順に実行されます。

1. preflight
2. RPM の入手（ダウンロード・ビルド・展開と検証）
3. リポジトリ
4. SELinux
5. secrets
6. パッケージ
7. MariaDB
8. RabbitMQ
9. memcached
10. Keystone
11. Glance
12. Placement
13. OVS/OVN
14. Neutron
15. Nova
16. nova-compute
17. 初期リソース
18. Horizon

各 API の動かし方は次のとおりです。

- **Web サーバ（`httpd`、mod_wsgi）：** Keystone、Placement、Neutron の API、
  Nova の compute API とメタデータ API
- **独自の unit：** Glance
- **無効化するもの：** 2026.1 では提供されなくなったバイナリを指すパッケージ付属の unit
  （`neutron-server` と Nova の API 用 unit）

完了時のバナーには、admin の資格情報の場所、ダッシュボードの URL、
コンピュートノードを追加するためのコマンド一式が表示されます。

**all-in-one が作成するもの。** 各リソースは名前で確認し、なければ作成します。

| リソース | 内容 |
|---|---|
| フレーバー | `m1.tiny`：1 vCPU、RAM 256 MiB、ディスク 1 GiB |
| イメージ | `cirros-0.6.3-x86_64`。アップロード前に SHA-256 ダイジェストで検証し、そのダイジェストをタグとして付けます |
| 外部ネットワーク | `hagistack-provider`：`physnet1` 上の flat な external ネットワーク。サブネットは Floating IP の範囲を持ち、DHCP を使いません |
| テナントネットワーク | `hagistack-tenant`（サブネット `hagistack-tenant-subnet`） |
| ルータ | `hagistack-router`：provider ネットワーク側にゲートウェイを持ち、テナントのサブネットにインターフェースを持ちます |
| セキュリティグループのルール | admin プロジェクトの `default` グループに SSH と ICMP を追加します |
| キーペア | `hagistack-key`（Nova が生成）。秘密鍵は `/etc/hagistack/hagistack-key` に mode `0600` で置きます |

## controller だけを導入し、あとでローカルにハイパーバイザを追加する

```sh
sudo ./hagistack controller                      # all-in-one と同じ設定もあわせて指定
```

`controller` は nova-compute 以外の all-in-one の phase をすべて実行します。
Keystone、Glance、Placement、Nova API/scheduler/conductor、OVN 付きの Neutron（コントローラはゲートウェイシャーシ）、Horizon、初期リソースです。
`openstack-nova-compute`、`libvirt`、`qemu-kvm` は入れません。**コンピュートノードができるまでゲストは起動できません**が、それが正常です。

あとで同じホストにハイパーバイザを追加するには：

```sh
sudo ./hagistack compute-add --local
```

コントローラに記録された RPM セット・管理 IP・リージョンを使い、コントローラの phase は再実行しません（資格情報・設定・データはそのまま）。
ハイパーバイザのパッケージを入れ、libvirt と nova-compute を起動し、このホストが `up` になるのを待って cell に登録します。
その後、このホストは `all-in-one` として記録されます。

導入済みホストで実行できるもの：

| 記録済みの役割 | `all-in-one` | `controller` | `compute-add --local` | リモートの `compute-add` |
|---|---|---|---|---|
| controller | 可（ハイパーバイザを追加） | 可（再実行） | 可 | 拒否 |
| all-in-one | 可（再実行） | 拒否 | 可（再実行） | 拒否 |
| compute | 拒否 | 拒否 | 拒否 | 可（再実行） |

役割は `/etc/hagistack/deployment.env` に記録します。Hagistack がサービスを取り除くことはありません。

## コンピュートノードの追加

各手順は、書かれているマシンで実行します。ノードごとに手順 1〜5 を繰り返します。

**1. コントローラで：** コンピュートノードに必要な資格情報をファイルに書き出します。
このコマンドは端末への出力を拒否します。

```sh
(umask 077; sudo ./hagistack compute-secrets --node NODE > compute-secrets.env)
```

`NODE` は新しいノードの短いホスト名（そのノードでの `hostname -s`）で、そのノードの OVN chassis 名になります。ノードごとに 1 回実行します。

`compute-secrets.env` を作るのは `hagistack` ではなくシェルなので、mode は umask で決まります。
上の `umask 077` によって、自分だけが読めるファイルになります。

このファイルに入るのは、コントローラの RPM セット識別子（`RPM_SET_SHA256`、秘密情報ではない）、`NODE` 用の新しい OVN southbound クライアント証明書（`OVN_SB_CHASSIS`、`OVN_SB_CA_CERT_B64`、`OVN_SB_CLIENT_CERT_B64`、秘密情報である秘密鍵の `OVN_SB_CLIENT_KEY_B64`。後述の「OVN southbound の TLS」を参照）と、次の 5 つの資格情報だけです。

- `RABBIT_PASS`
- `NOVA_SERVICE_PASS`
- `PLACEMENT_SERVICE_PASS`
- `NEUTRON_SERVICE_PASS`
- `METADATA_PROXY_SECRET`

データベースのパスワードや admin のパスワードは含まれません。

**2. 安全な経路でファイルを新しいノードにコピーし、** コントローラ側のコピーを削除します。

```sh
scp compute-secrets.env NODE:/tmp/
shred -u compute-secrets.env
```

**3. 新しいノードで：** 資格情報を配置します。

```sh
sudo install -d -m 0700 /etc/hagistack
sudo install -o root -g root -m 0600 /tmp/compute-secrets.env /etc/hagistack/secrets.env
shred -u /tmp/compute-secrets.env
```

**4. 新しいノードで：** `compute-add` を実行します。

```sh
cd hagistack/rocky10.3
# コントローラを公開リリース（github）で導入した場合
sudo ./hagistack compute-add --controller-ip CONTROLLER_MGMT_IP
# コントローラをソースビルドで導入した場合：再ビルドせずコントローラの RPM を使う
#   （コントローラで：sudo ./hagistack rpm-bundle --output /root/hagistack-rpms.tar）
sudo ./hagistack compute-add --controller-ip CONTROLLER_MGMT_IP \
    --rpm-source bundle --rpm-bundle /root/hagistack-rpms.tar
# コントローラを --repo-url で導入した場合
sudo ./hagistack compute-add --controller-ip CONTROLLER_MGMT_IP --repo-url URL
```

`compute-add` は資格情報を生成しません。`/etc/hagistack/secrets.env` がない場合、有効な `RPM_SET_SHA256` を含まない場合、このノードの名前の有効な OVN 証明書を含まない場合は停止します（コントローラでこのバージョンと `--node` を使って作り直してください）。
ほかの変更より**前に**コントローラのポートへの到達性を確認し、
このノードの RPM セットがコントローラと異なれば、パッケージをインストールする前に停止します。
また、このノードで Nova のデータベース接続設定が有効なまま残っている場合（`nova.conf` 以外に nova-compute が読むファイルも含む）は、nova-compute を起動せずに停止します。

このノードには、データベースへのアクセス権はありません（`nova.conf` のデータベース接続のキーはコメントアウトします）。
admin の資格情報も、provider ブリッジのマッピングもありません。

**5. コントローラに戻って：** 新しいホストを cell に登録します。

```sh
sudo ./hagistack discover-hosts
```

### OVN southbound の TLS（R3-R2）

OVN southbound DB の利用者は 3 種類で、それぞれ別の経路を使います。

| 利用者 | 経路 | 権限 |
|---|---|---|
| コントローラの Neutron（ML2、metadata agent） | Unix socket `/run/ovn/ovnsb-neutron.sock`（root:neutron 0660） | 全権限、ローカルのみ |
| コントローラの `ovn-controller` | ovn-ctl の socket `/run/ovn/ovnsb_db.sock` | 全権限、ローカルのみ |
| コンピュートノードの `ovn-controller` と metadata agent | TLS `MGMT_IP:6642`（`pssl`）とクライアント証明書 | OVN の RBAC ロール `ovn-controller` |

平文 TCP の待ち受けはありません。この環境の CA が発行した証明書を持たないクライアントは TLS ハンドシェイクを完了できません。RBAC ロールにより、コンピュートノードが変更できるのは OVN 標準の RBAC が chassis に認める範囲（証明書の CN で識別される自分の `Chassis`・`Chassis_Private`・`Encap` 行など）だけで、DB を管理 API として使うことはできません。

**ファイル：** コントローラは `openssl` で作る小さな CA を `/etc/hagistack/ovn-pki/`（root、0700）に置きます。`ca.key`、`ca.crt` と、発行した全証明書の写し（秘密鍵は含まない）を入れる `issued/` です。southbound サーバは `/etc/ovn/hagistack-sb/`（`sb-server.key` は root:openvswitch 0640、`sb-server.crt`、`ca.crt`）を使います。コンピュートノードは `ovn-controller` 用の証明書を `/etc/ovn/hagistack-sb/` に置き（`ovs-vsctl get-ssl` で確認できます）、metadata agent 用の写しを `/etc/neutron/ovn-sb/`（鍵は root:neutron 0640）に置きます。`ovn-ctl` は OVN を起動するたびに `chown -R openvswitch:openvswitch /etc/ovn` を実行するため、再起動後の `/etc/ovn/hagistack-sb/` のファイルの所有者は `openvswitch` になります（mode 0640 とグループ `openvswitch` は変わりません。このユーザーは OVN の DB と `ovn-controller` を動かしており、いずれにせよ鍵を読みます）。CA の秘密鍵が `/etc/hagistack/ovn-pki/` の外に出ることはありません。CA が署名するのは、サーバ証明書（`extendedKeyUsage=serverAuth`、subjectAltName に `MGMT_IP`）と chassis 証明書（`clientAuth`、CN はノードの短いホスト名）だけです。そのため chassis 証明書をサーバとして使うことも、その逆もできません。OVS はサーバの名前や IP を検査しません。信頼の根拠はこの環境専用の CA です。

**有効期間：** CA は 10 年、サーバ証明書と chassis 証明書は 730 日有効です。コントローラのコマンド（または `upgrade`）を再実行すると、サーバ証明書の残り期間が 30 日以内のとき、検証できなくなったとき、`MGMT_IP` 用でないときに新しいサーバ証明書を発行します。残り 30 日以内の証明書があると警告します。手動で確認するには：

```sh
sudo openssl x509 -in /etc/ovn/hagistack-sb/chassis.crt -noout -subject -enddate   # コンピュート
sudo ovn-appctl -t ovn-controller connection-status                                 # connected
```

**コンピュートノードの証明書の更新：** そのノードについて「コンピュートノードの追加」の手順 1（`compute-secrets --node NODE`）をもう一度実行し、手順 2〜3 でファイルを配置してから、同じオプションでそのノードの `compute-add` を再実行します。証明書ファイルを置き換え、metadata agent を再起動します。`ovn-controller` はファイルを自分で読み直します。

**更新・撤去で起きないこと（失効はありません）：** Hagistack の CA には証明書失効リスト（CRL）がなく、OVS/OVN の TLS も CRL を検査しません。chassis 証明書は、期限が切れるか CA を入れ替えるまで、その名前で有効なままです。
- 同じ CA で証明書を再発行しても（上の「更新」）、古い証明書は**無効になりません**。古い証明書と鍵で新しい TLS セッションを張れます。
- `ovn-sbctl chassis-del NODE` が消すのはデータベースの行だけです。証明書は失効せず、`ovn-controller` が動いたままのノードは数秒で chassis を登録し直します。
- 証明書を使えなくするのは、CA の更新（下記）か期限切れだけです。

**ノードの撤去：** 先にそのノードのサービス（少なくとも `ovn-controller` と `nova-compute`）を止めてから、コントローラで `openstack compute service delete` と `ovn-sbctl chassis-del NODE` を実行します。証明書は有効なままです。撤去したノードの `/etc/hagistack/secrets.env`、`/etc/ovn/hagistack-sb/`、`/etc/neutron/ovn-sb/` を削除し、そのノード、そのディスク、秘密ファイルの写しのいずれかを管理できなくなった場合は CA を更新してください。

**chassis の鍵が漏れたおそれがあるとき：CA の更新。** `/etc/hagistack/ovn-pki` を別の場所に移し（root だけが読める状態を保つ）、コントローラ自身のコマンド（`all-in-one` または `controller`）を再実行してから、すべてのコンピュートノードに新しい `compute-secrets --node` のファイルを渡して `compute-add` を再実行します。再実行で新しい CA とサーバ証明書ができ、旧 CA の証明書による新しい TLS セッションはその時点から拒否されます。既に張られている接続は再接続するまで残るため、コントローラで southbound DB を再起動して（`systemctl restart ovn-northd`）切断してください。これはメンテナンス作業として計画してください。その時点から、各コンピュートノードは新しいファイルで自分の `compute-add` を再実行するまで southbound DB から切り離されます。`ovn-controller` は再接続できず、既に動いているゲストには導入済みの OVS フローが残りますが、そのノードではインスタンスやポートの作成・変更はできず、metadata agent も DB に届きません。新しいファイルで再実行したノードは、再起動なしで再接続します。

**RBAC が防がないこと：** 認証済みの chassis はどれも southbound DB 全体を読めます。また OVN の RBAC は、どの chassis にも `Port_Binding` の一部の列（ポートの取得など）の更新を認めています。証明書は、認証されていないホストやローカルユーザーを締め出しますが、乗っ取られたコンピュートノードを無害にはしません。管理ネットワークは隔離してください。

**既存の複数ノード環境：** 先にコントローラを upgrade（または再実行）します。その時点から、旧設定のままのコンピュートノードは平文 TCP を使うため southbound DB に拒否され、その `nova-compute` は down と表示されます（更新後の RabbitMQ を使えないため）。そこで既に動いているゲストには導入済みの OVS フローが残ります（OVS はフローを保持します。ただし受入試験では OS 更新でゲストが停止していたため、この点は確認していません）。そのノードではインスタンスやポートの作成・変更はできず、この間に再起動したノードは更新するまで metadata サービスを得られません。この期間は短くしてください。次に、コンピュートノードごとに `compute-secrets --node NODE` でファイルを作って配置し、そのノードで `upgrade`（または `compute-add`）を実行します。秘密ファイルに自分の名前の有効な証明書がないコンピュートノードは、何も変更せずに実行を拒否します。平文 TCP に戻す切り替えはありません。

## 導入結果の確認

```sh
sudo ./hagistack status
```

`status` は次のものを表示します。

- phase の完了マーカー
- SELinux の現在のモードと起動時のモード、および Hagistack が SELinux に何をしたか
- 各サービス unit の状態

表示のうち `stage` と `unverified` の行は古い内容です（「[トラブルシューティング](#トラブルシューティング)」を参照）。

コントローラでは、root として次を実行します。

```sh
sudo -i
. /etc/hagistack/admin-openrc
openstack compute service list
openstack hypervisor list
openstack network agent list
openstack server create --flavor m1.tiny --image cirros-0.6.3-x86_64 \
    --network hagistack-tenant --key-name hagistack-key demo1
openstack server show demo1 -c status
openstack console log show demo1        # cloud-init の出力
```

**Horizon のサインインテスト。** `tests-horizon-login.sh` は、admin による実際のサインインを確認します。
次のすべてが成り立ったときだけ PASS になります。

- ログインの POST がリダイレクトを返す
- セッション cookie が発行される
- 保護されたページが `admin` として表示される
- 2 つの異常系のテストが、想定どおり失敗する

パスワードは `/etc/hagistack/admin-openrc` から読み、コマンドラインに出すことはありません。

```sh
sudo ./tests-horizon-login.sh
# 別のアドレスを使う場合：
sudo HZ_URL=http://MGMT_IP/dashboard ./tests-horizon-login.sh
```

終了コードは、`0` が PASS、`1` が FAIL、`2` がスクリプトを実行できなかったことを表します。

## Horizon

- **URL：** `http://MGMT_IP/dashboard/`。`httpd` がポート 80 で提供します。
- **ユーザー：** `admin`。パスワードは `/etc/hagistack/admin-openrc` の `OS_PASSWORD` です。
- **設定：** Hagistack は `/etc/openstack-dashboard/local_settings` に、目印を付けたブロックを追記します。
  静的アセットを再構築するのは、そのブロックが変わったときだけです。
- **httpd の drop-in：** `/usr/share/openstack-dashboard` への書き込みを許可する drop-in を追加します。
  ダッシュボードのパッケージが起動時に行う処理に、`ProtectSystem` のもとで必要になるためです。
- **`ALLOWED_HOSTS`：** 既定は管理 IP、短いホスト名、`localhost`、`127.0.0.1`、`[::1]` で、`*` は使いません。別名を許可する場合は `HORIZON_ALLOWED_HOSTS=host1.example.com,host2.example.com`（または `--horizon-allowed-hosts`）を指定します。値はカンマ区切りのホスト名/IPv4 で、ワイルドカード・空白・引用符は使えません。
- **本番 HTTPS：** 既定の HTTP 構成は管理ネットワーク上の検証用です。本番では TLS 終端リバースプロキシが `X-Forwarded-Proto: https` を送る構成で `HORIZON_HTTPS=yes`（または `--horizon-https yes`）を指定すると、`SECURE_PROXY_SSL_HEADER`、`SESSION_COOKIE_SECURE = True`、`CSRF_COOKIE_SECURE = True`、設定ホストの `CSRF_TRUSTED_ORIGINS` が書き込まれます。ダッシュボードは管理ネットワーク限定またはリバースプロキシで制限してください。HTTP のみの検証ホストで `HORIZON_HTTPS=yes` にしないでください。
- **セキュリティヘッダ：** 管理用 httpd drop-in が `X-Content-Type-Options`、`X-Frame-Options`、`Referrer-Policy` と `Content-Security-Policy-Report-Only` を設定します。CSP は `/dashboard` に限定した Report-Only であり、既存 Horizon の JavaScript/インラインスタイルを壊しません。ブラウザ検証と厳格化の承認までは CSP 対応済みとみなさないでください。`unsafe-inline` と `unsafe-eval` は許可しません。
- **コンソールタブ：** noVNC プロキシを導入しないため、使えません。
- **本番運用の信頼境界（R3-R1）：** `HORIZON_HTTPS=yes` では、Django は httpd に届いた `X-Forwarded-Proto: https` を信頼します。そのため次を守ってください。
  - リバースプロキシは**クライアント由来の `X-Forwarded-Proto` を除去し、自分の値で上書き**すること。素通しすると HTTP のクライアントが HTTPS を名乗れます。
  - 信頼するのは自分で運用するリバースプロキシだけです。バックエンド httpd（`MGMT_IP` の 80 番）への直接アクセスは、ネットワーク側でプロキシのアドレスだけに制限してください（Hagistack は firewalld を設定しません）。
  - `SESSION_COOKIE_SECURE`/`CSRF_COOKIE_SECURE` は Cookie を HTTPS でだけ送らせる設定です。TLS をプロキシで終端するときだけ設定され、HTTP のみのホストではサインインできなくなります。
  - `HORIZON_ALLOWED_HOSTS` はプロキシが転送する名前だけを（ワイルドカードなしで）指定してください。それ以外の `Host` は HTTP 400 になります。
  - 既定の HTTP 構成は管理ネットワーク上の検証用です。本番の推奨構成は、リバースプロキシで TLS 終端、`HORIZON_HTTPS=yes`、バックエンドはプロキシからのみ到達可能、です。
  - CSP は **Report-Only** で、違反を報告するだけで何も遮断しません。

  ここまでの検証は HTTP 応答（ステータス、ヘッダ、Cookie、ダッシュボード 15 画面、配信される Bootstrap 3.4.1）によるものです。実際の TLS リバースプロキシでの受入と、ブラウザでの JavaScript 動作試験（modal、dropdown、form）は実施していません。AngularJS（EOL）、Bootstrap 3.4.1（CVE-2024-6485、CVE-2025-1647）、jQuery UI（CVE-2022-31160）は既知のリスクとして残ります。

2026-09-29 に GCE 上で**検証済み**です。結果は次のとおりでした。

- ログインページが 200 を返した
- POST が 302 を返した
- セッション cookie が発行された
- 保護された 4 つのページが、ログインフォームなしで `admin` として 200 を返した
- `all-in-one` を再実行しても何も再構築・再起動されず、サインインも引き続き成功した

この結果は `tests-horizon-login.sh` の最初の版で得たものです。
より厳密にした現在の版は、2026-11-15 に GCE 上の実際の Horizon（実行 s66r5c、このリリースの RPM）で、サービス再起動の前後とも合格しました。

## Hagistack の再実行

`all-in-one` と `compute-add` は、再実行を前提に設計しています。

- 検証した all-in-one ノードでは、2 回続けて実行しても終了コードは 0 でした。
  スキップした phase も、再起動した unit もなく、ダッシュボードのアセットも再構築されませんでした。
- 2 回目の `compute-add` も終了コード 0 で、何も再起動しませんでした。

再実行したときの動作は次のとおりです。

- **資格情報：** 既存のものを再利用し、変更しません。
- **データベース：** 削除しません。
- **設定ファイル：** キー単位で編集します。サービスを再起動するのは、設定が実行中のプロセスより新しい場合だけです。
- **初期リソース：** 名前で確認し、なければ作成します。
- **リポジトリのファイル：** 内容が違うときだけ書き直します。

Hagistack は**ロールバックしません**。失敗したら原因を直し、同じコマンドをもう一度実行してください。

再実行は設定変更のための手段ではありません。既存のリソースやエンドポイントはそのまま残ります。

## コマンドリファレンス

```text
sudo ./hagistack all-in-one  [rpm options] [options]
sudo ./hagistack controller  [rpm options] [options]   ハイパーバイザなし
sudo ./hagistack all-in-one  --check [options]         preflight のみ。何も変更しない
sudo ./hagistack compute-add --local                   コントローラで実行。ハイパーバイザを追加
sudo ./hagistack compute-add --controller-ip IP [rpm options] [options]
sudo ./hagistack compute-secrets --node NODE > FILE    コントローラで実行。ノードごと。端末への出力は拒否
sudo ./hagistack rpm-bundle --output FILE              コントローラで実行。RPM セットを tarball に
sudo ./hagistack rpm-prepare [rpm options]             RPM の用意と検証のみ
sudo ./hagistack discover-hosts                        コントローラで実行。新しいコンピュートホストを登録
sudo ./hagistack status                                役割、RPM セット、phase、SELinux、サービスの状態
./hagistack --help | --version

rpm options: --rpm-source github|build|bundle|repo-url, --repo-url URL,
             --rpm-bundle FILE, --rpm-set-sha256 HEX, --rpm-lock-file PATH,
             --build-image REF@sha256:...
```

両方のモードで使えるオプションは次のとおりです。

- `--mgmt-ip`
- `--virt-type`
- `--region-name`
- `--env-file`
- `--check`

`all-in-one` と `compute-add` のオプションは、「[設定](#設定)」の表にあります。

| 終了コード | 意味 |
|---|---|
| 0 | 成功 |
| 1 | 設定または preflight のエラー。あるいは、チェックに失敗して実行を止めた |
| 2 | 使い方の誤り（未知のコマンドやオプション） |
| 4 | 最後まで実行したが、依存するサービスに到達できず phase をスキップした。導入は**未完了**。原因を直して再実行する |
| その他の非ゼロ値 | あるコマンドが失敗し、その時点で実行が止まった |

## 機密ファイルと生成されるファイル

| パス | 内容 | mode |
|---|---|---|
| `/etc/hagistack/` | Hagistack の設定ディレクトリ | `0700` |
| `/etc/hagistack/secrets.env` | 生成したすべての資格情報（Horizon のシークレットキーを含む）。コンピュートノードでは、受け取った 5 つのキーだけ | `0600` |
| `/etc/hagistack/admin-openrc` | `openstack` CLI 用の admin 資格情報 | `0600` |
| `/etc/hagistack/hagistack-key` | キーペア `hagistack-key` の秘密鍵 | `0600` |
| `/etc/hagistack/deployment.env` | このホストの役割、アドレス、RPM セット識別子。秘密情報なし | `0600` |
| `/var/lib/hagistack/state/` | phase の完了マーカーと、SELinux に対して行ったことの記録 | — |
| `/var/lib/hagistack/rpms/` | `github` と `bundle` の検証済み RPM セット | — |
| `/var/lib/hagistack/rpm-build/` | ソースビルドの作業領域と、ビルド入力ごとの検証済み結果 | — |
| `/etc/yum.repos.d/hagistack-*.repo` | Hagistack が追加したリポジトリ | — |
| `/etc/selinux/config` | 同梱ポリシー導入時は `SELINUX=enforcing`（ポリシーが使えない場合のみ Permissive フォールバック） | — |
| `./hagistack.env` | あなたの設定。パスワードを書いてはいけません | — |

## トラブルシューティング

- **「the published release accepts only the RPM set pinned in its lock」と出る。**
  指定した RPM セット（`bundle`、`build` の結果、別の lock）が、`rocky10.3/rpm-release.lock` の固定するリリースセットではありません。`--rpm-source github` か、そのセットそのものの bundle を使ってください。保全中の `rocky10.2-rpms-2026.1` は `rocky10.2/` でのみ固定されています。
- **ダウンロードや検証に失敗する。**
  何もインストールしていません。Hagistack はビルドへ切り替えません。ネットワークかミラーを直して再実行するか、自分で `--rpm-source build` を選んでください。
- **「Switching the package set of a running cloud is an upgrade」と出る。**
  通常のコマンドは暗黙の RPM セット変更を拒否します。明示的な `hagistack upgrade` を使ってください（「既存環境からのアップグレード」を参照）。同コマンドも未承認の移行は拒否し、DB と設定をバックアップします。
- **リポジトリが「does not offer openstack-keystone」と出る（`--repo-url`）。**
  URL は、`repodata/` を持つディレクトリ（`createrepo_c` を実行済みのもの）を指している必要があります。
  このノードから読めることも必要です。
- **`delorean-component-*` のリポジトリが有効だという警告が出る。**
  次のコマンドで無効にします。

  ```sh
  dnf config-manager --set-disabled 'delorean-component-*'
  ```

  有効なままだと、導入されるのは単一の OpenStack リリースではなくなります。
- **ゲストが「Refusing to bind port … no OVN chassis for host」で失敗する。**
  そのノードの Nova のホスト名と OVN のシャーシ名が一致していません。
  Hagistack は両方を短いホスト名に設定します。
  各ノードに、互いに異なり変わらない短いホスト名があることを確認してから、再実行してください。
- **`error:` の行が出ないまま実行が止まる。**
  Rocky 用スクリプトは、止まった行を表示しないことがあります。
  出力の最後にある `==>` の手順が、失敗した phase です。
- **`compute-add` が「the controller is not reachable on every port」で止まる。**
  パッケージはまだインストールしていません。
  コントローラで表示されたポートを確認し、2 台の間のファイアウォールも確認してください。

## 既存環境からのアップグレード

`rocky10.3` は前回世代を明示的に置き換えるリリースであり、通常コマンドの `rpm_guard_consistency`（暗黙変更の拒否）は維持したまま、`upgrade` だけを明示的な移行経路とします（P2-R1-A M-06〜M-09 の是正を含む）。

```sh
# dry-run（何も変更せず、ロックも状態ファイルも作らない）
sudo ./hagistack upgrade --rpm-source build --check

# 実際の更新（UPGRADE_ALLOWED_TRANSITIONS に旧:新の完全一致ペアが必要）
sudo ./hagistack upgrade --rpm-source build --from-rpm-set <旧セットSHA-256>
```

- **サポートする移行経路：** 公開済みの Rocky Linux 10.2 リリース（`rocky10.2-rpms-2026.1`）から最終 Rocky Linux 10.3 セットへの移行だけをサポートします。未公開の候補（P3-E などの内部ビルド）からの移行はサポートしません。10.2 から 10.3 への OS 更新を含む移行にはメンテナンス時間が必要です。コントロールプレーンのサービスと RabbitMQ が止まり、OS 更新と再起動の間はゲストも止まります。無停止移行や、ゲスト通信が途切れないことは提供・保証しません。
- 旧セットだけでなく、準備した**新セットも承認対象**です。`UPGRADE_ALLOWED_TRANSITIONS` は `OLD_SHA256:NEW_SHA256` の完全一致ペアのリストです。このリリースに記載するペアは、公開済み 10.2 リリースからこのリリースのセットへの `0b61c809…:95fdfe6b…`（サポート経路）の 1 つだけです。未公開の内部ビルドは記載しません。このリリースは GPG 署名していません。将来署名したセットは identity が異なり、独自の承認ペアが必要になります。`--from-rpm-set`/`--to-rpm-set` は任意の厳密照合、`--repo-url` は拒否します。
- **R3-R2 の upgrade で起きること：** upgrade（と再実行）で、southbound の平文 TCP 待ち受け `ptcp:6642` を TLS（`pssl:6642`、RBAC ロール `ovn-controller`）と Neutron 用 Unix socket に置き換え、OVN の CA とサーバ証明書を作ります。旧設定のままのコンピュートノードは、新しい `compute-secrets --node` のファイルで upgrade するまで拒否されます。順序とその間に動き続けるものは「OVN southbound の TLS」を参照してください。all-in-one ノードも、controller と同じく RabbitMQ の移行中は RabbitMQ をループバックだけで待ち受けます。これで、`compute-add` で追加したリモートのコンピュートノードが、RabbitMQ 4.4 が起動を拒否する原因となる一時キューを作れなくなります。単一ノードの all-in-one では RabbitMQ の再起動が 1 回増えます。
- **R3-R1 の upgrade で起きること：** upgrade（と再実行）で、OVN northbound DB の接続先は TCP 127.0.0.1:6641 から Unix socket `/run/ovn/ovnnb-neutron.sock`（root:neutron 0660）に移り、nova-api には専用のロックディレクトリが用意されます。ポリシー更新前から `haproxy_t` の外で動いている OVN metadata proxy（haproxy）は停止され、metadata agent が `haproxy_t` で起動し直します。その数秒間はゲストの metadata を取得できません。制限ドメインで起動し直さない proxy があれば、続行せずに失敗します。
- **メッセージが残る旧 RabbitMQ キュー（R3-R1）：** upgrade はキューを quorum/stream として作り直し、vhost `/` の旧 classic キューを削除しますが、メッセージが残るキューは削除しません。この確認をバックアップ前に行うようにしました。何も変更せずに、キュー名と件数を示して停止します。そのキューを空にするか移行してから `--resume` で再実行してください（R3-R1 より前は、`--resume` が拒否される DB phase 開始後に初めて検出されていました）。quorum/stream キューはメッセージごと維持されます。既に 4.x の RabbitMQ（以前の段階移行済み）は、`khepri_db` が有効であることを理由に拒否されなくなりました。
- **P3-D のアップグレード強化。** `dnf upgrade` 後に、インストール済みパッケージを対象セットの完全な NEVRA/arch に照合して是正します（OS/EPEL の再ビルドが新しい場合は明示的なローカルダウングレードを含む）。`openvswitch3.5-selinux-policy` のような新規必須対象パッケージを導入し、退役 RDO 残骸と EPEL 重複を整理し、セット全体を再検証します。RabbitMQ の段階移行は旧分割 Erlang/RabbitMQ クロージャを除去してから上流の単一 Erlang パッケージを導入し、旧非 durable ユーザ exchange を常に削除します（RabbitMQ 4.4 には `delete_exchange` CLI がないため `rabbit_exchange:delete/3` を使用）。移行は 3.13.7/26.2.5 → 4.2.8/27.3.4.21 → 4.4.2/29.2 の 2 段階です。WSGI キャッシュと OVS ファイルは、Enforcing でサービスが使う前に再ラベル付けします。
- すべての変更コマンドと upgrade は、状態や RPM キャッシュを変更する前にホスト全体の operation lock を取得し、ロック取得後に `deployment.env` と状態を再検証します。生存中オーナーは拒否し、dead PID・boot id・`/proc` starttime（PID 再利用）で stale と証明できる場合だけ退避・回収します。通常コマンドは未完了の upgrade state があると拒否します。
- 順序は、対象セットの準備・検証（サービス稼働中）→ ディスク確認 → ロール別の制御プレーン unit のみ停止（OVS/OVN データプレーン、libvirt と稼働中ゲスト、MariaDB、RabbitMQ、memcached は維持）→ バックアップ（DB dump と `/etc`/設定、`SHA256SUMS` と内容を検証）→ リポジトリ設定 → 停止状態で dnf upgrade と NEVRA 検証 → RPM scriptlet による unit 起動を検出したら停止して失敗（DB/設定 phase へ進まない）→ 初めて `DB_STARTED=1` を保存 → DB migration を含む冪等な設定・サービス phase → 健全性確認・Keystone token → 最後に `deployment.env` 更新、です。バックアップ失敗時は元々稼働していた unit だけ再開し、dnf を実行しません。バックアップ対象の設定パスは製品固定のリストで、環境変数では上書きできません。ロールごとの必須パスが存在しシンボリックリンクでないこと、tar 一覧に全パスが含まれることを検証し、空・不正な旧環境変数による設定除外を拒否します（M-12）。パッケージ更新後は上流署名済み RabbitMQ 4.4.2 / Erlang 29.2 が実際に導入されていることも確認し、旧 EOL の分割 Erlang/RabbitMQ が残るホストは DB/設定 phase へ進まずフェイルクローズします（3.13→4.4 の直接移行は対応済みと扱いません）。
- 状態は `/var/lib/hagistack/upgrade/state.env`（原子的 0600、厳密検証）に保存します。`--resume` は `DB_STARTED=0`、旧/新セット・ロール一致、再検証済みバックアップがある場合だけ許可します。`DB_STARTED=1` 後は自動再開も RPM だけの復旧も拒否し、バックアップと旧セットから復旧します（[設計記録の 8 章](../docs/ROCKY_10_3_UPGRADE_DESIGN.md)）。
- リモート compute は先に controller を更新し、`compute-secrets --node NODE` を再生成して新 `RPM_SET_SHA256` を含めて配置してから当ノードで `upgrade` を実行します（コントローラと異なる対象セットは拒否）。
- RPM セットの検証は fail-closed です（M-10/M-11: 重複・欠落・余剰・シンボリックリンク・不正種別・所有権/権限の拒否、ディレクトリ全数検査、検証後再確認、インストール直前の再検証、DNF へのローカル RPM 直接指定とインストール後 NEVRA+arch 照合）。リリースチャネルは既定の `rpm-release.lock` のみで決まります。このリリースの lock は `LOCK_STATUS=published`・`RPM_SIGNATURE_POLICY=digest-pinned` で、移行先は固定セット `95fdfe6b…` と完全一致する必要があり、それ以外に受け入れるのは移行中の許可済み公開 10.2 移行元セットだけです（「[リリースの完全性](#リリースの完全性gpg-署名なし)」参照）。`--repo-url` は拒否します。`signed` の公開 lock なら `rpm-signing-keys` の承認鍵（空。このリリースでは不使用）による署名が必須になります。`LOCK_STATUS=candidate` は開発候補で、警告付きで digest を検証します。
- ローカルでは単体・モックテストが通ります。シェルテストは bash 4 以上と Rocky 系環境が必要です。P3-E では候補 identity `153c0f0a…` の `tests/run-all.sh` が commit `585a571` の使い捨て Rocky Linux 10.3 x86_64 KVM VM 上で成功しました（upgrade 156/0、全スイート成功。使い捨て鍵だけを使った実 gpg/rpm 署名テストを含む）。変更対象の 7 個の Python 定義は `%check` に成功し、独自 OVS 3.5.5 の再ビルドでは全 2729 テストのうちテスト 1154 が 1 回失敗した後、自動の対象再実行で成功しました（4 skipped）。その後の controller 先行移行強化と OVN 冪等修正は最終ツリーで `tests/test-upgrade.sh` 172/0 と実機 controller+compute 受入で確認しました。257 RPM / 119 SRPM 候補セットの release check（repo/repodata、notices、branding、119 SRPM すべての `HAGISTACK-LICENSE`）も成功しています。
- **P3-D 実装者による実機受入（独立監査は未完了）：** 使い捨て Rocky Linux 10.3 x86_64 KVM VM 上で、最終 bundle からの新規 `all-in-one` は全 phase 完了・SELinux Enforcing・AVC 0 でした。node check、2 ゲスト（SSH、metadata、ping、Floating IP）、Horizon admin ログイン、署名付きイメージ E2E（6/6: 有効な RSA-PSS / ECDSA-P384 は起動し、改ざん・誤署名・未信頼証明書・必須プロパティ欠落は拒否）が成功しました。再起動後はサービスが再登録され、SELinux Enforcing・AVC 0 を維持し、ゲストは SHUTOFF（libvirt-guests の自動起動なし）から Nova 経由で起動して元の IP/FIP と SSH/ping/metadata を維持し、`all-in-one` 再実行も exit 0 でした。実 10.2 環境を OS 10.3 に移行して旧ゲストを復旧した後、最終 `hagistack upgrade`（`0b61c809…` → `d6f3c4ff…`）が完了しました（段階 RabbitMQ 移行、旧 RDO/OVS/EPEL 整理、パッケージ照合、SELinux Enforcing）。旧ゲストは ACTIVE のまま SSH/metadata/ping/FIP が通り、Enforcing AVC は 0 でした（旧 Permissive 配備時代の permissive=1 AVC 244 行が同じホストの audit.log に残る）。`controller` + リモート `compute-add` は、配備、discover-hosts、計算ノードに配置された 2 ゲスト（SSH/ping/metadata、Floating IP）、compute 再起動後の再登録とゲスト復旧、`compute-add`/`controller` の冪等な再実行に成功し、両ノードとも Enforcing・AVC 0 でした。詳細は非公開の P3-D レビューパックにあります。これらの P3-D の結果は以前の候補セットのものです。リリースしたセット `95fdfe6b…` は「リリースの完全性」を参照してください。

### 既存 Rocky Linux 10.2 利用者向け：cursive/cryptography 互換と移行（P3-E M-21）

公開済み `rocky10.2-rpms-2026.1`（`0b61c809…`）には `python3-cursive-0.2.3-3`
が含まれます。Rocky Linux 10.2/10.3 の `python3-cryptography` 49 はバイナリ
SECT 曲線 4 種（`SECT571K1`, `SECT409K1`, `SECT571R1`, `SECT409R1`）を削除
したため、cursive 0.2.3-3 は暗号検証メソッド一覧の構築時に import で失敗
します。cursive を import するサービス／設定生成（Glance/Nova、
`nova-manage api_db sync` など）が起動できない場合があります。

- **影響条件:** 10.2 環境で `python3-cursive-0.2.3-3` と
  `python3-cryptography` 49 以降が同居する場合。cryptography 49 未満で現在
  正常稼働している利用者は現時点では壊れていませんが、OS 10.2→10.3 移行で
  cryptography 49 が入るため影響し得ます。
- **安全な修正方法:** 最終 10.3 リリース／bundle に含まれる
  `python3-cursive-0.2.3-4.el10` を導入します。上流 0.2.3 と同じソースで、
  `cursive/signature_utils.py` から存在しない SECT 曲線エントリ 4 行だけを
  除いたものです。NIST P-384/P-521、RSA、DSA、ハッシュ検証経路は変更しません。
  新規構築は不要で、既存ゲストとデータはそのまま保持できます。
- **既存 10.2 環境の推奨移行手順:** 1) 最終 10.3 bundle を取得する。2) 10.2
  ホストのサービスが正常なうちに `python3-cursive-0.2.3-4.el10.rpm` だけを
  `dnf` で導入し、`python3 -c "import cursive.signature_utils"` を確認する。
  3) 手順に従い Rocky 10.2→10.3 の OS アップグレードを行い、再起動して既存
  ゲスト／サービスを確認する。4) 最終 10.3 の `hagistack` と bundle を使い、
  `UPGRADE_ALLOWED_TRANSITIONS` の承認済み `OLD:NEW` ペアを指定して
  `hagistack upgrade` を実行する（cryptography 50.0.1、cffi 2.0.0 など 10.3
  セットを導入）。5) 再起動と再実行、既存ゲストの疎通を確認する。
- **すでに cryptography 49 で壊れた 10.2 ホスト:** サービス再開前に同じ
  `python3-cursive-0.2.3-4.el10.rpm` を導入します。`nova-manage api_db sync`
  などデータ移行が途中失敗した場合は、先に変更前バックアップを復元してから
  cursive 修正を適用し、再実行します。
- **サポート対象外:** cursive 0.2.3-3 のまま cryptography 49 以降を使う、
  署名検証を無効化・弱体化する別修正、移行前提としての新規構築強制、下記の
  段階 RabbitMQ 移行を飛ばすこと。

### 検証済みアップグレードバックアップからの復元（P3-E M-23）

RPM の単純なダウングレードは完全復元ではありません。データベース、`/etc`、
RabbitMQ のデータ・definitions・Erlang cookie、OVSDB スナップショットを旧
RPM セットと一致させる必要があります。検証済みバックアップ
（`/var/lib/hagistack/upgrade/backup-<UTC>/`）は全 OpenStack/RabbitMQ サービス
停止後、RabbitMQ feature flags 有効化**前**に作成され、`SHA256SUMS`、
`config.tar`（固定ロール設定パス）、`openstack-databases.sql`、
`rabbitmq-definitions.json`、`rabbitmq-config.tar`、`rabbitmq-data.tar`
（`.erlang.cookie` を含む）、`rabbitmq-pre-upgrade-state.txt`、旧 RPM セット
（旧セットディレクトリがある場合は `old-rpms.tar`）、OVSDB/OVN スナップショット
（`ovsdb-*.db`）を含みます。`hagistack upgrade` はパッケージ変更前と再開前に
これを検証します。復元手順:

1. 制御対象サービス（`httpd`、Glance API、Nova compute/conductor/scheduler、
   Neutron 4 unit、`rabbitmq-server`）を停止する。壊れた状態のまま新しい
   install／`upgrade` を実行しない。
2. 必要なら旧セット対応の旧 `hagistack`／ソースツリーを用意し、`SHA256SUMS`
   を検証する。失敗状態を記録した後でのみ
   `/var/lib/hagistack/upgrade/state.env` を退避・削除する。
3. 旧 RPM セットディレクトリ（または `old-rpms.tar`）から旧セットの検証済み
   identity で旧 RPM を復元する。10.2 から移行したホストでは旧 Hagistack
   セットに加えて、退役した RDO RabbitMQ 3.13.7 と分割 Erlang/OTP 26.2.5 の
   19 RPM も必要になる。正確な NEVRA はバックアップの
   `rabbitmq-pre-upgrade-state.txt`（`rabbitmq_rpms=`／`erlang_rpms=`）に記録
   されているので、その 19 RPM を保持したコピー（または旧デプロイ時に使用した
   固定 URL の写し）から用意する。`lksctp-tools` などのベース OS 依存は署名済み
   Rocky/EPEL リポジトリから導入する。旧 RDO リポジトリは可変・廃止済みのため
   復元時に依存しない。その後 `tar -xf config.tar -C /` で `/etc` を戻し、
   `rabbitmq-config.tar`／`rabbitmq-data.tar`（`rabbitmq:rabbitmq` 所有と
   cookie のモード（通常 0400）を保持）を戻す。tar 展開は SELinux ラベルを
   復元しないため、隔離サービスを起動する前に展開したツリーを
   `restorecon -RF /etc/rabbitmq /var/lib/rabbitmq`（および復元した `/etc`
   設定）でラベル付けし直す。Enforcing では `var_lib_t` の cookie は拒否される。
   `/var/lib/rabbitmq` を展開する前に旧 runtime と同じバージョンの
   `rabbitmq-server` を起動しない（feature flag 前のデータを新しい runtime で
   開かない）。MariaDB は
   `mariadb < openstack-databases.sql`、必要なら OVSDB スナップショットも戻す。
   definitions は `rabbitmq-data.tar` に含まれる状態を優先し、
   `rabbitmqctl import_definitions` を使う場合は旧 broker 起動後に同じ
   runtime/version に対してだけ行う（別 version のデータに上書きしない）。
4. 旧 RabbitMQ、MariaDB、OVS/OVN、OpenStack unit を起動し、旧 runtime、
   キュー、既存ゲスト、Horizon、API、node checks を確認する。
   `DB_STARTED=1` 前の失敗なら、原因修正とバックアップ再検証のうえ文書化された
   `--resume` も選択可能。`DB_STARTED=1` 後は自動再開・RPM のみのロールバックを
   拒否します。
5. 受入完了までバックアップと証跡を保全する。既存の 10.2 公開 bundle／tag／
   Release は変更しません。

## 検証環境

> **履歴記録（Rocky Linux 10.2）：** 以下の GCE 検証は Rocky Linux 10.2 と前回リリースで実施したものです。履歴として保全しています。Rocky Linux 10.3 の受入（新規 `all-in-one`、公開済み 10.2 環境からの移行、`controller` + リモート `compute-add`、再起動、SELinux Enforcing）は 2026-12-19〜21 に使い捨て Rocky Linux 10.3 KVM VM で実施し、非公開のレビューパックに記録しています。

Google Compute Engine 上で、2026-09-29 に検証しました。

- **イメージ：** 標準の `rocky-linux-10`（Rocky 10.2）
- **仮想化：** ネスト仮想化を有効にし、`virt_type=kvm` で動作
- **ビルド用 VM：** n2-standard-4（使用後に削除）
- **node1：** n2-standard-4、ディスク 60 GB で `all-in-one`
- **node2：** n2-standard-2、ディスク 40 GB で `compute-add`
- **SELinux：** permissive

確認できたことは次のとおりです。

- 実際の `dnf install` が完了した
- すべての phase が、スキップなしで完了した
- Keystone、Glance、Placement、Neutron、Nova へのトークン認証付き呼び出しが成功した
- OVN のシャーシが 2 つ登録された
- 両方のノードが、コンピュートサービスとハイパーバイザの一覧で `up` になった
- node1（18 秒）と node2（12 秒）でゲストが ACTIVE になった
- node1 で cloud-init が完了した
- 別々のノード上のゲスト同士が ping で通信でき、そのパケットを Geneve トンネル上で捕捉した
- Horizon に admin でサインインできた
- 両方のノードで、再実行が終了コード 0 で何も再起動しなかった

Horizon は最後に追加しました。
追加した後に node1 を確認し直し、ほかのサービスが引き続き応答すること、ゲストが引き続き ACTIVE になることを確かめました。

**2026-11-09（0.2.0-rocky、実装者による受入。独立監査は未実施）：** GCE 上の Rocky 10.2 VM 4 台で、
`--rpm-source build`（ホスト上のコンテナで 195 RPM をビルド）、`controller` の後の `compute-add --local`、
`all-in-one --repo-url`、リモートの `compute-add` 2 台（`--rpm-source bundle` と、模擬リリースサーバに対する `--rpm-source github`）を検証しました。
すべてのハイパーバイザでゲストが起動し、ノード間で疎通しました。再実行は exit 0 で、再起動はありませんでした。
実際の GitHub Release は未公開で、未試験です。
詳細は非公開の受入記録にあります。

**2026-11-15/16（stage 6-6-R5、`rocky10.2-rpms-2026.1`）：** GCE 上で、このリリースが公開する RPM セットそのもの（実行 s66r5c、セット `0b61c809…`）で `all-in-one` を受け入れました。
`controller` とリモートの `compute-add` ノードは実行 s66r5d で受け入れました（compute の再起動、再登録、何も変更しない `compute-add` の再実行、SSH・metadata・ノード間通信を伴うゲスト）。
s66r5d は同じソース（同じ 195 パッケージのバージョン）からの再ビルドで実行しました。ビルドはバイト単位では一致しないため、公開するバイナリそのものではありません。
実際の GitHub Release からのダウンロードは未試験です。
詳細は非公開の受入記録にあります。

## 既知の制約

- **OVN southbound へのアクセス（R3-R2）：** northbound DB には `/run/ovn/ovnnb-neutron.sock`（root:neutron 0660、TCP なし）からしか到達できません。southbound DB は、Neutron を専用の Unix socket で、コンピュートノードを chassis ごとの証明書と OVN の RBAC ロール `ovn-controller` を使う TLS でだけ受け付けます（「OVN southbound の TLS」を参照）。残る制約：OVS/OVN の TLS には失効リストがありません（chassis を削除するか CA を更新します）。認証済みの chassis はどれも southbound DB 全体を読め、`Port_Binding` の一部の列を更新できます（OVN の RBAC の設計）。OVS はサーバの名前を検査しないため、信頼の根拠はこの環境専用の CA です。管理ネットワークは隔離してください。
- **nova-api の RPC 呼出し（R3-R1 で修正）。** RabbitMQ queue manager を有効にした構成で、httpd 内の nova-api が `/var/lib/nova/tmp` に oslo.concurrency のロックを取ろうとし、SELinux が httpd の書込みを許さないため、console output などの API からの RPC 呼出しが HTTP 500 になっていました。nova-api は `/etc/nova/nova-api-lock.conf` で `/var/lib/nova/api-lock`（`nova_api_lock_t`）を使うようになりました。

**含まれないもの**

- **provider NIC の接続。** provider NIC を `br-ex` に**接続しません**。
  自分で NIC を接続するまで、provider ネットワークと Floating IP は物理 LAN に到達しません。
- **その他のサービス。** Cinder（ボリューム）、Swift などの OpenStack サービスは導入しません。
- **noVNC。** コンソールプロキシは導入しません。
  `openstack-nova-novncproxy` を自分で導入する場合、このパッケージは `novnc` を Recommends（弱い依存）にしている点に注意してください。
  通常の `dnf install` では `novnc` も一緒に入ることがありますが、`install_weak_deps=False` では入りません。
  プロキシは既定で `/usr/share/novnc` を配信し、このディレクトリがないと終了するため、その場合は `novnc` も導入してください。
  別のディレクトリを指定する構成（例：`/etc/sysconfig/openstack-nova-novncproxy` の `OPTIONS="--web <dir>"`）では、そのディレクトリの内容を配信します。
- **SELinux ポリシー。** Enforcing では RDO の EL6/EL7 向けポリシーではなく、Hagistack 独自の限定的な `openstack-selinux` ポリシー（`selinux/`）を使います。対象はこのツリーが導入するサービスと構成に限られます。ポリシーを導入・ロードできない場合に警告付きで Permissive にフォールバックしますが、本番用のサポート構成ではありません。新規 Rocky Linux 10.3 ノードと 10.2→10.3 移行経路で Enforcing を検証した詳細は P3-D レビューパックを参照してください。
- **ファイアウォール。** ホストファイアウォールは設定しません。
  API、RabbitMQ、OVN southbound データベース、memcached は管理ネットワーク上で待ち受けます。
  ノードは信頼できるネットワークに置いてください。
- **パッケージの署名。** Hagistack 独自の RPM には GPG 署名がなく、公開 lock が SHA-256 で固定します（`RPM_SIGNATURE_POLICY=digest-pinned`、「[リリースの完全性](#リリースの完全性gpg-署名なし)」参照）。SHA-256 だけでは配布元の真正性は証明されません。NFV は gpgcheck=1/repo_gpgcheck=1 です（OVS を除外し OVN のみ）。P3-D2 は未署名の RDO ランタイム 68 RPM を除去しました。67 個は固定した上流/PyPI ソースからここでビルドし、未使用の 1 依存は削除しました。RabbitMQ 4.4.2 と Erlang/OTP 29.2 は固定した公開鍵で検証する上流署名付き RPM で、`gpgcheck=1` のローカルリポジトリから配信します。退役した未署名 EOL RabbitMQ 3.13.7 / Erlang 26.2.5 クロージャは段階移行の入力以外は拒否します。サービスは oslo.messaging の quorum キューと stream fanout を使うため、`/etc/rabbitmq/rabbitmq.conf` に非推奨の `deprecated_features.permit.transient_nonexcl_queues` 許可設定は不要です。
- **RabbitMQ のアドバイザリ（2026-12-22 確認）。** 最終の RabbitMQ 4.4.2 は、GitHub の `rabbitmq/rabbitmq-server` に公開されたどのアドバイザリの影響範囲にも入っていません。4.4 を記載しない 3 件（AMQP 0-9-1 の不完全メッセージ、AMQP メッセージ変換、推測可能な direct reply-to キー）は、上流の修正と思われるコミットが 4.4.2 に含まれていますが、アドバイザリでは確認できないため未検証です。10.2 → 10.3 のアップグレード中に短時間だけ動く中間版 RabbitMQ 4.2.8 は、多くのアドバイザリの影響範囲に入ります。その多くは Hagistack が有効にしないプラグインや機能（management、MQTT、STOMP、Web MQTT/STOMP、LDAP、OAuth 2、federation、shovel、stream プロトコルなど）のものです。残りは AMQP 本体に関するものです。4.2.8 はアップグレード中だけ、OpenStack サービスを止め、待ち受けを 127.0.0.1 に限定して動くため、その間に接続できるのは controller 上のローカルプロセスだけです。修正済みの 4.2.x（4.2.10 以降）はオープンソースのパッケージとして公開されていません。4.2.9 はこのうち AMQP 本体の 2 件を修正します。4.2.8 を固定した中間版のまま使い、この残余リスクを受け入れています。
- **Open vSwitch / OVN の供給。** P3-D は独自 `openvswitch3.5` 3.5.5 RPM（固定 tarball とパッチ 0001/0002/0003、`python3dist(ovs)`/`python3.12dist(ovs)` provides を含む）を検証済みセットに組み込み、NFV リポジトリから OVS を除外します。OVN は署名済み NFV `ovn26.03-26.03.3-109.el10s` のままです。新規構築・アップグレード・再起動を KVM VM で検証しました。パッチ 0002 は上流の正式修正ではなく Hagistack 独自の緩和措置で、OVS テスト 1154 は既知の flake です（自動再実行で成功）。
- **実機での挙動。** unit/state の挙動はモックテストに加え、P3-D の範囲では Rocky Linux 10.3 KVM VM の実機受入を非公開 P3-D レビューパックに記録しています。ホストファイアウォール（`firewalld`）有効時の配備は未検証です。

**未検証のもの**

- **実際の GitHub Release からのダウンロード。** アセットのダウンロードは GitHub の代わりのローカルサーバで試験しました。公開リリースからのダウンロードは公開後に確認します。
- **別媒体のバックアップ。** 外付け SSD 上のアーカイブはバックアップではありません。Owner による別媒体へのコピーと、そこからの復元は未検証です。
- **テナントネットワークより外のネットワーク：** 物理 LAN を経由する経路と、ホストの外から Floating IP に到達すること（Floating IP の割当・保持は検証済みですが、外部からの通信は未検証です）
- **ライブマイグレーション**
- **3 台以上の構成**（controller 1 台 + compute 1 台を検証）
- **他の EL10 系ディストリビューション**
- **ホストファイアウォールが有効なホスト**
- **`qemu` ソフトウェアエミュレーション**（ネスト KVM 上の `virt_type=kvm` のみ使用）
- **データベース移行後の自動ロールバックや RPM のみによるインプレース復旧**（非対応。手動バックアップ復元手順のみ）
- **Horizon 前段の実 TLS リバースプロキシとブラウザ試験。**

**サポート外のもの**

- x86_64 以外のアーキテクチャ

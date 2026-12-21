# Third-party notices for the Hagistack Rocky Linux 10.3 RPM release (candidate)

This file is copied into every release candidate by `make-rpm-release.sh`.

## What the licence of each file is

- Hagistack's own work is under the MIT License in `LICENSE`: the `hagistack`
  script, the build scripts, and the RPM packaging in `packaging/` (the package
  definitions `packaging/defs/*.toml`, the spec generator `packaging/genspec.py`
  and the files in `packaging/files/`, such as systemd units, sudoers and
  logrotate files), and the narrow SELinux policy in `selinux/`
  (`openstack-selinux`). Every source RPM carries this licence as `HAGISTACK-LICENSE`.
- **The software inside the RPMs is not.** Each piece of software is under its
  own licence, as stated in the licence texts it ships; the RPMs install those
  texts under `/usr/share/licenses/` (some subpackages rely on the copy in the
  package they depend on, and a few carry the licence inside the packaged files,
  as noted below). Almost all of it is OpenStack projects
  under the Apache License 2.0. An RPM's `License:` tag (also listed in
  `PACKAGE_MANIFEST.tsv`) is a summary of those licences; it does not replace
  the licence texts.
- The RPMs are generated from Hagistack's own package definitions. They are
  **not** generated from RDO distgit packaging: no RDO spec file or other RDO
  packaging file is used as an input. (A byte comparison of the earlier 264
  candidate packages, binary and source, with RDO's packaging files found only
  the two upstream Neutron commits in `third-party/neutron/`, which RDO also
  carries; the later P3-D packages are built from pinned upstream sources and
  the same own definitions.) Hagistack's own unit, logrotate, sudoers and
  configuration files share short lines with RDO's (keywords, commands and
  paths); none is a copy. (Release candidates up to rc4 were built from RDO
  distgit by the older path, `build-rpms.sh`.) So that rc4 installations
  upgrade cleanly, the package names, installed paths, modes, owners and the
  configuration directory layout follow rc4's binary packages. They were taken
  from rc4's package metadata, not from the contents of RDO's files.
- Sources: OpenStack release tarballs are checked against the SHA-256 pinned in
  the definition and against their upstream GPG signature, with the OpenStack
  release key pinned in `gazpacho.manifest`. The 55 definitions built from PyPI
  sdists (including the P3-D2 replacements of the former unsigned RDO Python
  dependencies) are checked against their pinned SHA-256 only; PyPI sdists have
  no upstream signature to check. The Open vSwitch 3.5.5 source tarball is
  pinned by SHA-256 and its signed git tag metadata is recorded in
  `ovs/ovs-candidate.manifest`.
- RDO's binary repositories are used only inside the disposable build container
  for build dependencies; no RDO binary repository is enabled on nodes. No
  package from RDO is part of this release or installed on a node (P3-D2
  removed the last unsigned RDO runtime closure).
- `third-party/` holds the files Hagistack redistributes from other projects,
  each with its own licence: upstream Neutron changes (`third-party/neutron/`),
  Glance security backports (`third-party/glance/`), a Horizon security backport
  (`third-party/horizon/`), a glance_store security backport (`third-party/glance_store/`)
  — all Apache-2.0 — and licence texts for the XStatic RPMs and for the
  P3-D2 rebuilt packages whose upstream sdists do not carry a licence file
  (`third-party/licenses/`), and the OVS lldpd patch licence (`ovs/LICENSE-lldpd.txt`).  Each patch directory has its own `NOTICE.md` with
  upstream commits, Gerrit links, SHA-256 digests and conflict notes.

## Source code

Every binary RPM is built from a source RPM published with it, in
`hagistack-srpms-<TAG>.tar`. Each source RPM holds the spec, the upstream source
archive (with its signature and the signing key where upstream signs it), the
pinned patches and licence texts, Hagistack's own files, and `HAGISTACK-LICENSE`.
`make-rpm-release.sh` refuses a candidate in which a binary has no source RPM, a
source RPM has no binary, a binary's `SOURCEPKGID` is not the header digest of
the source RPM it names, or a source RPM's `HAGISTACK-LICENSE` is missing or
differs from `LICENSE`.

## Changes made to the upstream sources

Hagistack changed the files listed here from the upstream release they come from.
The notice of these changes is carried in four places:

- **The spec file of the source RPM.** Each change is there, in its `Patch`
  lines and its `%prep`, `%build` and `%install` sections.
- **Inside the binary RPMs.** Two groups of source packages carry a list of
  their changes.
  - **Nineteen with changes declared in their definitions** (`changes` in
    `packaging/defs/`): Neutron, Horizon, Glance, glance_store, qrcode,
    barbicanclient, keystoneauth1, keystonemiddleware, Keystone, Placement,
    Nova, openstacksdk, os-ken, cursive, Django, django-compressor, cotyledon,
    sqlparse and pysaml2.
  - **The 47 that build HTML documentation.** `genspec.py` adds one change to
    each of them: the documentation theme's logos are replaced (see below).

  From these lists:
  - every binary package built from them that installs files installs the list as
    `/usr/share/hagistack/changes/<package>/HAGISTACK-CHANGES` (an extras
    subpackage installs no file, only requirements, and carries none);
  - the `%changelog` of those binary packages repeats it.

  The notice is a plain file, not documentation. rpm marks every file under
  `/usr/share/doc` as documentation, and an install with
  `--setopt=tsflags=nodocs` (or `rpm --excludedocs`) leaves such files out; the
  notice is therefore not put there. `make-rpm-release.sh` refuses a release in
  which a binary package with files lacks the notice, carries it twice, carries it flagged
  as documentation, or carries a notice other than the one its spec writes.
- **Inside the changed files**, where their format allows. Each changed file that
  is installed and takes `#` comments (Python and shell sources, the generated
  configuration samples) gets one comment line saying that it is changed and
  pointing to `HAGISTACK-CHANGES`. The line goes after a `#!` line and a Python
  coding line, so neither moves. A changed Sass file (Horizon's
  `themes/default/_variables.scss`) gets the same line as a `//` comment. The definitions list these files
  (`mark_files`), and the release check refuses a set in which one of them lacks
  the line. The other changed files carry no line inside them:
  - Hagistack's images that replace upstream's, and the documentation theme's
    replaced images, are image files. They are Hagistack's own files, and the
    SVGs and PNGs say so in a comment or a text chunk.
  - Built documentation is generated, and the edited `doc/source/conf.py` and
    `requirements.txt` files are not installed. The one line changed in the
    documentation theme's `combined.css` carries its own `/* Hagistack: ... */`
    comment.
  - Horizon's removed leftover file is not shipped at all.
- **This file and `third-party/`.**

Whether the notices above meet §4(b) of the Apache License 2.0 is a legal
judgement that this file does not make.

The list has four kinds of change:
- **upstream changes Hagistack backports** (the Neutron patches);
- **Hagistack's own edits** (requirements, shebangs, Sphinx settings);
- **changes made by the RPM build tools** (shebang rewriting);
- **generated files.**

Hagistack's own packaging files (units, sudoers, logrotate and the like) are not
changes to upstream files; they are new files under the MIT License.

- **Neutron 28.0.2** (`openstack-neutron`, `openstack-neutron-common`,
  `python3-neutron` and the other packages from the same source RPM):
  - Two upstream Neutron commits are applied as `Patch0001` and `Patch0002`
    (`third-party/neutron/`). They change
    `neutron/common/ovn/constants.py`,
    `neutron/plugins/ml2/drivers/ovn/mech_driver/mech_driver.py`,
    `neutron/plugins/ml2/drivers/ovn/mech_driver/ovsdb/impl_idl_ovn.py` and
    `neutron/plugins/ml2/drivers/ovn/mech_driver/ovsdb/maintenance.py`.
    `third-party/neutron/NOTICE.md` says how the patches differ from the
    commits as published upstream.
  - `requirements.txt`: the version is dropped from the `psutil` requirement.
  - `neutron/tests/fullstack/servers/metadata.py`: the shebang
    `#!/usr/bin/env python` becomes `#!/usr/bin/python3`.
- **Horizon** (`python-django-horizon` source RPM):
  - `requirements.txt`: the `tzdata` requirement is removed.
  - The installed `manage.py` gets the shebang `#!/usr/bin/python3`.
  - **The OpenStack logo is replaced with Hagistack's own images.** These are
    `static/dashboard/img/logo.svg`, `logo-splash.svg`, `favicon.ico`,
    `apple-touch-icon.png` and `safari-pinned-tab.svg`, and the material theme's
    inline logo (`openstack-one-color.svg` and its unused `-alt` variant). Each
    is replaced in the source tree before the static files are collected. An
    unused leftover of upstream's, `openstack-one-color-alt.svg.old` (the
    OpenStack wordmark), is removed.
  - `openstack_dashboard/themes/default/_variables.scss`: the glyphicons font
    path `$icon-font-path` becomes `../../horizon/lib/bootstrap_scss/fonts/bootstrap/`
    (upstream: `../../bootstrap/fonts/bootstrap/`). That is where Horizon
    collects the fonts of the `XStatic-Bootstrap-SCSS` package. Upstream's path
    names a directory nothing provides, so each of the five font requests was
    answered 404. No font is copied: the fonts stay in their own package (see
    "JavaScript, CSS and fonts used by the dashboard").
  - `/etc/openstack-dashboard/local_settings` is upstream's
    `local_settings.py.example` with Hagistack's changes, each marked with a
    "Hagistack:" comment. Among them, the page title is set to
    `SITE_BRANDING = 'Hagistack Dashboard'` (upstream: `OpenStack Dashboard`).
- **python-cursive (`cursive` 0.2.3):** four binary SECT ECC curve entries
  (`ec.SECT571K1`, `SECT409K1`, `SECT571R1`, `SECT409R1`) are removed from
  `cursive/signature_utils.py`; Rocky Linux 10.3's cryptography 49 no longer
  provides those classes, so keeping them would make import fail. The remaining
  NIST P-384/P-521 curve checks, RSA and DSA paths are unchanged.
- **qrcode** (`python3-qrcode`): the `#!/usr/bin/env python` shebang line is
  removed from the Python modules that have one.
- **python-barbicanclient, python-keystoneauth1, python-keystonemiddleware**:
  `doc/source/conf.py`, one Sphinx extension is removed from the list of
  extensions so that the documentation builds.
- **Configuration samples** that Keystone, Neutron and Placement generate at
  build time from their upstream sources: option values that would name the
  build machine are replaced with placeholders. Nova's generated samples carry
  upstream's own placeholders and are only checked.
- **Keystone:** `tools/sample_data.sh` (installed as
  `/usr/share/keystone/sample_data.sh`) gets its shebang rewritten by rpm
  (`#!/usr/bin/env bash` becomes `#!/usr/bin/bash`).
- **Nova:** `nova/tests/unit/ssl_cert/new_cert.sh` (in `python3-nova-tests`) gets
  the same rewriting.
- **HTML documentation (47 source packages).** It is built with OpenStack's
  documentation theme, `openstackdocstheme`. The theme's OpenStack logo images
  and its favicon are replaced in the built HTML with Hagistack's own; see
  "Trademarks". In the theme's `_static/css/combined.css`, the `.note` rule
  loses `url('../images/side-note-pointer.gif') no-repeat left center` and keeps
  its background colour. The theme does not ship that image (3.5.0 or master),
  so every page's request for it was answered 404. Sphinx's notes use the more
  specific `.admonition.note` rule, which sets the background again, so the image
  was never shown. The documentation text and the theme's other files are
  unchanged.
- **openstacksdk:** `openstack/tests/ansible/hooks/post_test_hook.sh` (in
  `python3-openstacksdk-tests`) gets its shebang rewritten by rpm (`#!/bin/sh`
  becomes `#!/usr/bin/sh`).
- **os-ken:** `os_ken/tests/mininet/run_mnet-test.sh` (in `python3-os-ken`), the
  same rewriting.
- **Shebangs, every package.** rpm's build policy (`brp-mangle-shebangs`, part of
  Rocky Linux's `redhat-rpm-config`) rewrites `#!/usr/bin/env python3` and similar
  interpreter lines of executable files to `#!/usr/bin/python3`; in Neutron this
  touches executable modules such as `neutron/cmd/destroy_patch_ports.py`.
- **Generated files.** The builds compile translation catalogues (`.po` to `.mo`)
  and generate files from the upstream sources (configuration samples, man pages,
  Horizon's collected static files). These are new files made from upstream
  files, not edits of them.

## Licence texts per package

Some subpackages install no licence text of their own: meta and service
subpackages, `-tests` packages and extras that depend on the package carrying the
text, and the documentation packages `openstack-glance-doc`,
`python-cinderclient-doc` and `python-keystonemiddleware-doc`, whose texts are in
the other packages built from the same source RPM. Font Awesome and term.js carry
their licence inside the packaged files. Every text is in the release asset. If
you redistribute single packages, include the licence texts of the source RPM
they come from.

## Own packages replacing the former unsigned RDO dependencies (P3-D2)

The 68 unsigned RDO Python/font RPMs are no longer pinned or installed.
`dibbler-client` was removed as an unused requirement of Neutron 28, which
deleted its Dibbler integration. The other 67 former RDO binary packages are
replaced or obsoleted by 45 Hagistack definitions in `packaging/defs/`, built
from pinned upstream sources (SHA-256 in `gazpacho.manifest`; each source RPM
contains its upstream licence text and `HAGISTACK-LICENSE`). Those definitions
produce 45 binary packages with the same names as the former RDO packages for
the 26 Python modules and 19 XStatic libraries. They use epoch 1 so the
Hagistack build supersedes the unsigned RDO build on upgrade (Kombu also uses
release 2 because RDO shipped it with epoch 1, release 1). The 19 unified
`python3-XStatic-*` packages obsolete the 22 old RDO split
`xstatic-*-common`, `bootswatch-common`/`-fonts`, `mdi-common`/`-fonts` and
`roboto-fontface-common`/`-fonts` packages, and the upgrade removes any that
remain. Their licences are:

| Package (RPM) | Version | Licence |
|---|---|---|
| `python3-amqp` | 5.2.0 | BSD-3-Clause |
| `python3-aniso8601` | 9.0.1 | BSD-3-Clause |
| `python3-binary-memcached` | 0.31.2 | MIT |
| `python3-cotyledon` | 2.2.0 | Apache-2.0 |
| `python3-django-appconf` | 1.2.0 | BSD-3-Clause |
| `python3-django-compressor` | 4.7.0 | MIT |
| `python3-django-debreach` | 2.1.0 | BSD-2-Clause |
| `python3-django` | 5.2.20 | BSD-3-Clause |
| `python3-elementpath` | 4.5.0 | MIT |
| `python3-etcd3gw` | 2.4.1 | Apache-2.0 |
| `python3-eventlet` | 0.40.0 | MIT |
| `python3-flask-restful` | 0.3.10 | BSD-3-Clause |
| `python3-httplib2` | 0.22.0 | MIT |
| `python3-kombu` | 5.3.7 | BSD-3-Clause |
| `python3-ldappool` | 3.0.0 | MPL-1.1 OR GPL-2.0-or-later OR LGPL-2.1-or-later |
| `python3-pysaml2` | 7.4.2 | Apache-2.0 |
| `python3-retrying` | 1.3.3 | Apache-2.0 |
| `python3-rjsmin` | 1.3.0 | Apache-2.0 |
| `python3-simplegeneric` | 0.8.1 | ZPL-2.1 |
| `python3-sqlparse` | 0.5.3 | BSD-3-Clause |
| `python3-statsd` | 3.2.1 | MIT |
| `python3-typing-extensions` | 4.12.2 | PSF-2.0 |
| `python3-uhashring` | 2.3 | BSD-3-Clause |
| `python3-vine` | 5.1.0 | BSD-3-Clause |
| `python3-xmlschema` | 2.4.0 | MIT |
| `python3-yappi` | 1.6.0 | MIT |

Sources for these packages are PyPI sdists pinned by SHA-256 (the same package
definitions also list the project, tarball and digest). Their licence texts are
installed under `/usr/share/licenses/<package>/`; where the sdist has no licence
file, an upstream licence text is pinned in `third-party/licenses/` and installed
as that package's licence. The packages do not come from RDO packaging.

Django 5.2.20, django-compressor 4.7.0 and cotyledon 2.2.0 carry downstream
build-metadata changes recorded in their definitions and installed
`HAGISTACK-CHANGES`: the first two declare setuptools newer than Rocky Linux
10.3's 3.12 toolchain (setuptools 69) and PEP 639 license fields; cotyledon
2.2.0 uses a PEP 639 license string with setuptools 69. The definitions rewrite
those fields to the equivalent pre-PEP 639 table form, relax the setuptools
lower bound, and remove django-compressor's Django 6.0/6.1 classifiers that
setuptools 69 does not recognize. Django's project-template `manage.py-tpl`,
sqlparse's `cli.py` and pysaml2's `src/saml2/authn_context/timesync.py` start
with an ambiguous `#!/usr/bin/env python` shebang; the definitions rewrite it
to `python3` for Rocky's brp-mangle-shebangs. No upstream Python code is
changed.

## Open vSwitch own package (P3-D1)

`openvswitch3.5` 3.5.5 is built from the pinned upstream
`openvswitch-3.5.5.tar.gz` (SHA-256 in `ovs/ovs-candidate.manifest`,
`https://www.openvswitch.org/releases/openvswitch-3.5.5.tar.gz`) with the three
reviewed patches recorded in that manifest: an upstream lldpd heap OOB read fix
(CVE-2026-46433, ISC licence in `ovs/LICENSE-lldpd.txt`), Hagistack's candidate
CVE-2026-36499 thread-count bound mitigation (not an upstream fix), and an EL10
package-name port of the upstream spec. The OVS package is licensed ASL 2.0,
LGPLv2+ and SISSL as stated by upstream; `python3-openvswitch3.5` is ASL 2.0.
The own RPM set includes `openvswitch3.5`, `openvswitch3.5-selinux-policy`,
`python3-openvswitch3.5` and the other subpackages built from the same SRPM.
The NFV OVS 3.5.3-5 package is excluded.

## SELinux policy package (P3-D/P3-E)

`openstack-selinux` 1.0.0 is Hagistack's own MIT-licensed package built from
`selinux/os-hagistack.cil` and `selinux/openstack-selinux.spec`; it does not
reuse RDO's EL6/EL7 policy or spec. The CIL module `os-hagistack` contains only
the narrow allow rules, the custom `hagistack_wsgi_cache_t` file type, and the
`hagistack_placement_port_t` port type (TCP 8778) listed in
`selinux/README.md`; P3-E adds the observed least-privilege rules for
Neutron's rootwrap/privsep helper (with `XDG_CACHE_HOME` kept on the private
typed cache), the OVN metadata `haproxy_t` process and the `virtlogd_t`
CAP_DAC_OVERRIDE needed for nova-owned console logs. It grants no permissive
domain and no unconfined access. The P3-E package set also replaces the former
EPEL pyOpenSSL dependency with `python-pyOpenSSL` 26.5.1 built from the pinned
upstream PyPI sdist (PYPI row in `gazpacho.manifest`), and carries the
Hagistack-written glance_store 5.4.1-3 CVE-2026-51773 mitigation patch 0002.

## Repositories the RPMs need, not part of this release

The RPMs install only together with packages from these repositories, which the
Hagistack installer configures. Their packages are under their own licences and
are distributed by their own projects:

- Rocky Linux 10 BaseOS, AppStream and CRB (GPG-signed distribution repositories);
- EPEL 10 (`epel-release`, GPG-signed packages);
- the CentOS Stream 10 NFV SIG Open vSwitch/OVN repository,
  `https://mirror.stream.centos.org/SIGs/10-stream/nfv/$basearch/openvswitch-2/`
  (`gpgcheck=1`, `repo_gpgcheck=1`, pinned key). Hagistack's own Open vSwitch
  3.5.5 RPM now supplies OVS; the NFV repository is excluded from offering
  `openvswitch3.5*`/`python3-openvswitch3.5*` and is kept only for the signed
  OVN 26.03.3-109 packages;
- the pinned third-party runtime closure in `rocky10.3/external-deps.lock`:
  only the two upstream-published, OpenPGP-signed RPMs (`rabbitmq-official`:
  RabbitMQ 4.4.2, MPLv2.0/MIT/ASL 2.0/BSD; `erlang-official`: Erlang/OTP 29.2,
  ASL 2.0) whose SHA-256 and primary signing key fingerprints are pinned and
  verified against public keys in `rocky10.3/external-deps-keys/SIGNING-KEYS`.
  `hagistack` verifies the exact files into the local `file://` repository
  `hagistack-external-deps-signed` with `gpgcheck=1`. P3-D2 removed the 68
  unsigned RDO Python dependency RPMs (`rdo-deps`): 67 are now built here from
  pinned upstream sources (see the section below) and the unused
  `dibbler-client` requirement was removed from `openstack-neutron`. The
  retired EOL unsigned RDO RabbitMQ 3.13.7 / Erlang 26.2.5 closure is no longer
  pinned or installed;
- `rocky10.3/rabbitmq-staged-upgrade.lock` pins the upstream-signed
  intermediate RabbitMQ 4.2.8 and Erlang/OTP 27.3.4.21 RPMs used only during
  the staged migration from the old 10.2 stack (SHA-256, size, URL and signing
  key fingerprint, verified before DNF uses the local `gpgcheck=1` repository).
  The mutable RDO `deps/latest`, `build-deps/latest` and `rabbitmq`
  repositories are not enabled on nodes; `build-deps` is used only inside the
  disposable build container. No RDO OpenStack component (`delorean-component-*`)
  repository is enabled.

## JavaScript, CSS and fonts used by the dashboard

`openstack-dashboard` does not ship copies of the JavaScript and CSS libraries
Horizon uses. Its httpd drop-in rebuilds the static tree before httpd starts,
from the XStatic packages installed on the node. Each library therefore reaches a
node only in its own XStatic package, under that package's licence:

- built and released here: `python3-XStatic`, `-Angular`, `-Angular-Bootstrap`,
  `-Angular-FileUpload`, `-Angular-Gettext`, `-Angular-Schema-Form`,
  `-Angular-lrdragndrop`, `-Bootstrap-Datepicker`, `-Bootstrap-SCSS`, `-D3`,
  `-Font-Awesome`, `-Hogan`, `-JSEncrypt`, `-Jasmine`, `-JQuery`,
  `-JQuery-Migrate`, `-JQuery-quicksearch`, `-JQuery-TableSorter`,
  `-jquery-ui`, `-mdi`, `-objectpath`, `-Rickshaw`, `-roboto-fontface`,
  `-smart-table`, `-Spin`, `-term-js`, `-tv4`, `-bootswatch`, and
  `python3-qrcode`;
- every XStatic package Horizon needs is now built here from its pinned PyPI
  sdist (P3-D2), so no XStatic package comes from RDO. The older XStatic sdists
  carry no licence file; the upstream licence text is pinned in
  `gazpacho.manifest` (`LICENSE` rows) and `third-party/licenses/`, and installed
  by the package.

Notes on the XStatic packages built here:

- **jQuery TableSorter 2.14.5** is dual licensed by its author under MIT and GPL.
  Hagistack distributes it under the MIT License
  (`third-party/licenses/LICENSE-jquery-tablesorter-2.14.5.txt`).
- **Font Awesome 6.2.1** (`python3-XStatic-Font-Awesome`): icons CC BY 4.0, fonts
  SIL OFL 1.1, code MIT, as its own `LICENSE.txt` states. The brand icons
  represent trademarks of their owners; the licences do not grant trademark
  rights.
- **term.js 0.0.7** (`python3-XStatic-term-js`) is MIT licensed by Christopher
  Jeffrey (full text in `term.js`). Its header states that parts derive from
  Fabrice Bellard's jslinux terminal, used "with the author's permission".

## Trademarks

The OpenStack word mark and the OpenStack logos are trademarks of the OpenStack
Foundation d/b/a Open Infrastructure Foundation ("OpenInfra"). Rocky Linux and
Font Awesome are trademarks of their owners. The names are used here only to say
what the software is and what it runs on. This release is not an OpenStack
release, is not "OpenStack Powered" or "OpenStack Compatible", and is not
affiliated with, endorsed by or sponsored by OpenInfra, the Rocky Enterprise
Software Foundation or Fonticons, Inc. The licences listed above cover
copyright; they grant no trademark rights.

**The dashboard shows Hagistack's own logo**, not the OpenStack logo. Horizon's
images that show the OpenStack logo are replaced (see "Changes made to the
upstream sources"). `make-rpm-release.sh` refuses a release in which any RPM
still carries one of them. The images are Hagistack's own work, generated from
geometry by `packaging/branding/make-branding.py`, and are under the MIT
License. That licence covers copyright; it is not a trademark licence for the
Hagistack name or logo.

**The HTML documentation shows Hagistack's logo too.** The 46 `*-doc` packages
and `python3-os-brick`, which carries its HTML documentation, are built with
OpenStack's documentation theme, `openstackdocstheme`.
- After the HTML is built, the theme's OpenStack logo images
  (`_static/images/logo-full`, `logo-vert`, `openstack-logo-full` and
  `openstack-logo-vert`, as `.svg` and `.png`) and its favicon
  (`_static/favicon.ico`) are replaced with Hagistack's.
- The build stops if one of those files is missing, or if any file under
  `_static/` whose name says "logo", or any `.ico` there, is not one of
  Hagistack's.
- `make-rpm-release.sh` refuses a release in which any RPM carries one of the
  theme's logo images, or a documentation tree lacks Hagistack's.

The rest of the theme stays as upstream ships it:
- **The page header still links to `https://www.openstack.org/`**, and the
  header menus and the footer link to the sites and social-network accounts of
  OpenStack and of the OpenInfra Foundation. The footer has the networks' icons
  (Facebook, LinkedIn, Twitter, YouTube).
  These are the upstream project's documentation pages and say what they are.
- **`python3-XStatic-Font-Awesome`** contains the Font Awesome brand icons
  (`brands.*`, `fa-brands-400.*`), which show the logos of other companies.

Hagistack does not change these files.

## Code inside the Horizon source

`python3-django-horizon` contains `horizon/static/horizon/lib/jquery/jquery.bootstrap.wizard.js`,
which is part of the Horizon source release. Its author dual licenses it under
MIT and GPL; it is distributed here under the MIT License:

```
The MIT License (MIT)

Copyright (c) 2013 - Vincent Gabriel & Jason Gill

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Generate deterministic PACKAGE_MANIFEST.tsv, SPDX 2.3 SBOM and build
provenance summary from a built Hagistack RPM set. Stdlib + rpm command only.

This is the P3-D version of the P3-B packaging helper: the candidate set now
also contains the own Open vSwitch 3.5.5 RPM and the P3-D2 rebuilt dependencies,
so provenance includes the OVS manifest, the signed external-deps lock and the
staged RabbitMQ upgrade lock.
"""
import argparse
import hashlib
import json
import subprocess
import time
from pathlib import Path


def sha256(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def qf(path, fmt):
    return subprocess.check_output(
        ["rpm", "-qp", "--nosignature", "--qf", fmt, str(path)],
        text=True, stderr=subprocess.STDOUT).rstrip("\n")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--set-dir", required=True)
    ap.add_argument("--out-dir", required=True)
    ap.add_argument("--product-root", required=True)
    ap.add_argument("--label", default="P3-D")
    args = ap.parse_args()
    sd = Path(args.set_dir)
    od = Path(args.out_dir)
    pr = Path(args.product_root)
    od.mkdir(parents=True, exist_ok=True)
    repo = sd / "repo"
    rpms = sorted(repo.glob("*.rpm"), key=lambda p: p.name)
    if not rpms:
        raise SystemExit("no binary RPMs in repo/")
    srpms = sorted((sd / "srpms").glob("*.src.rpm"), key=lambda p: p.name)

    # PACKAGE_MANIFEST.tsv (same columns as P3-B evidence, with buildhost)
    mf = od / "PACKAGE_MANIFEST.tsv"
    rows = []
    with open(mf, "w", encoding="utf-8") as fh:
        fh.write("file\tname\tepoch\tversion\trelease\tarch\tlicense\tsourcerpm\tsha256\tbuildhost\n")
        for p in rpms:
            vals = qf(p, "%{NAME}\t%{EPOCHNUM}\t%{VERSION}\t%{RELEASE}\t%{ARCH}\t%{LICENSE}\t%{SOURCERPM}\t%{BUILDHOST}").split("\t")
            if len(vals) != 8:
                raise SystemExit(f"unexpected rpm query for {p.name}: {vals!r}")
            name, epoch, ver, rel, arch, lic, srpm, host = vals
            digest = sha256(p)
            rows.append(dict(file=p.name, name=name, epoch=epoch, version=ver,
                             release=rel, arch=arch, license=lic, sourcerpm=srpm,
                             sha256=digest, buildhost=host, path=p))
            fh.write(f"{p.name}\t{name}\t{epoch}\t{ver}\t{rel}\t{arch}\t{lic}\t{srpm}\t{digest}\t{host}\n")

    created = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    packages = []
    rels = []

    def sid(prefix, name, epoch, ver, rel, arch):
        raw = f"{prefix}-{name}-{epoch}-{ver}-{rel}-{arch}"
        safe = "".join(c if c.isalnum() or c in ".-" else "-" for c in raw)
        return "SPDXRef-Package-" + safe

    for r in rows:
        pid = sid("bin", r["name"], r["epoch"], r["version"], r["release"], r["arch"])
        packages.append({
            "SPDXID": pid,
            "name": r["name"],
            "versionInfo": f"{r['epoch']}:{r['version']}-{r['release']}.{r['arch']}",
            "downloadLocation": "NOASSERTION",
            "filesAnalyzed": False,
            "licenseConcluded": "NOASSERTION",
            "licenseDeclared": r["license"] or "NOASSERTION",
            "copyrightText": "NOASSERTION",
            "checksums": [{"algorithm": "SHA256", "checksumValue": r["sha256"]}],
            "sourceInfo": f"SOURCERPM={r['sourcerpm']} BUILDHOST={r['buildhost']}",
            "externalRefs": [{
                "referenceCategory": "PACKAGE-MANAGER",
                "referenceType": "purl",
                "referenceLocator": f"pkg:rpm/rocky/{r['name']}@{r['epoch']}:{r['version']}-{r['release']}?arch={r['arch']}",
            }],
        })
        rels.append({"spdxElementId": "SPDXRef-DOCUMENT", "relationshipType": "DESCRIBES", "relatedSpdxElement": pid})
    for p in srpms:
        vals = qf(p, "%{NAME}\t%{EPOCHNUM}\t%{VERSION}\t%{RELEASE}\t%{ARCH}\t%{LICENSE}").split("\t")
        if len(vals) != 6:
            raise SystemExit(f"unexpected srpm query for {p.name}")
        name, epoch, ver, rel, arch, lic = vals
        digest = sha256(p)
        pid = sid("src", name, epoch, ver, rel, arch)
        packages.append({
            "SPDXID": pid,
            "name": name,
            "versionInfo": f"{epoch}:{ver}-{rel}.{arch}",
            "downloadLocation": "NOASSERTION",
            "filesAnalyzed": False,
            "licenseConcluded": "NOASSERTION",
            "licenseDeclared": lic or "NOASSERTION",
            "copyrightText": "NOASSERTION",
            "checksums": [{"algorithm": "SHA256", "checksumValue": digest}],
            "externalRefs": [{
                "referenceCategory": "PACKAGE-MANAGER",
                "referenceType": "purl",
                "referenceLocator": f"pkg:rpm/rocky/{name}@{epoch}:{ver}-{rel}?arch={arch}&repository_id=source",
            }],
        })
        rels.append({"spdxElementId": "SPDXRef-DOCUMENT", "relationshipType": "DESCRIBES", "relatedSpdxElement": pid})
    sbom = {
        "spdxVersion": "SPDX-2.3",
        "dataLicense": "CC0-1.0",
        "SPDXID": "SPDXRef-DOCUMENT",
        "name": f"Hagistack Rocky Linux 10.3 RPM set ({args.label})",
        "documentNamespace": f"https://hagistack.invalid/spdx/rocky10.3-{args.label}",
        "creationInfo": {"created": created, "creators": [f"Tool: hagistack-gen-sbom.py ({args.label}; rpm headers + SHA-256)"]},
        "packages": packages,
        "relationships": rels,
    }
    (od / "SBOM.spdx.json").write_text(json.dumps(sbom, indent=2, sort_keys=True) + "\n", encoding="utf-8")

    prov = [
        f"Hagistack Rocky Linux 10.3 build provenance ({args.label})",
        "==============================================================",
        f"generated_utc={created}",
        f"binary_rpm_count={len(rows)}",
        f"source_rpm_count={len(srpms)}",
        f"package_manifest_sha256={sha256(mf)}",
        f"sbom_sha256={sha256(od / 'SBOM.spdx.json')}",
    ]
    for label, p in [
        ("gazpacho_manifest", pr / "rocky10.3/gazpacho.manifest"),
        ("ovs_candidate_manifest", pr / "rocky10.3/ovs/ovs-candidate.manifest"),
        ("selinux_policy_cil", pr / "rocky10.3/selinux/os-hagistack.cil"),
        ("selinux_policy_spec", pr / "rocky10.3/selinux/openstack-selinux.spec"),
        ("external_deps_lock", pr / "rocky10.3/external-deps.lock"),
        ("rabbitmq_staged_upgrade_lock", pr / "rocky10.3/rabbitmq-staged-upgrade.lock"),
        ("rpm_sha256sums", sd / "RPM-SHA256SUMS"),
        ("build_env_lock", sd / "build-env.lock"),
    ]:
        prov.append(f"{label}_sha256={sha256(p) if p.is_file() else 'MISSING'}")
    prov += [
        "source_pin_manifest=rocky10.3/gazpacho.manifest (OpenStack tarball URLs/signatures/patches, PyPI tarball SHA-256, license files)",
        "ovs_source=openvswitch-3.5.5.tar.gz + 3 patches pinned in rocky10.3/ovs/ovs-candidate.manifest",
        "selinux_source=rocky10.3/selinux/os-hagistack.cil + openstack-selinux.spec (Hagistack MIT policy)",
        "build_environment=rocky10.3/build-in-container.sh builder-repo-files.sha256 + build-env.lock + per-package build logs",
        "note=SBOM/provenance generated from actual RPM headers and file hashes; not a vulnerability scan or production signature.",
    ]
    (od / "BUILD-PROVENANCE.txt").write_text("\n".join(prov) + "\n", encoding="utf-8")
    print(f"generated manifests for {len(rows)} binary RPMs / {len(srpms)} source RPMs")


if __name__ == "__main__":
    main()

<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

# Podman storage backends

This document records why `ltspice-linux` uses a dedicated rootless
fuse-overlayfs store when possible and a normal-store native OverlayFS fallback.
It separates upstream behavior from measurements made on the development
machine. The measurements are evidence for this design, not universal
performance promises.

## Public design

The CLI chooses one backend internally. Users invoke the same commands in both
cases:

```text
scripts/ltspice build INSTALLER
scripts/ltspice version
scripts/ltspice run DECK
scripts/ltspice batch DIRECTORY
scripts/ltspice storage
```

The preferred backend supplies these supported Podman global options on every
command:

```text
--root GRAPHROOT
--runroot RUNROOT
--storage-driver overlay
--storage-opt overlay.mount_program=/absolute/path/to/fuse-overlayfs
```

The graph root is
`$XDG_DATA_HOME/ltspice-linux/podman/storage`, falling back to
`$HOME/.local/share/ltspice-linux/podman/storage`. Runtime state is
`$XDG_RUNTIME_DIR/ltspice-linux/podman`; if `XDG_RUNTIME_DIR` is unavailable, a
private, host-UID-specific directory below `${TMPDIR:-/tmp}` is used. The runner
requires absolute, non-symlinked, invoking-user-owned paths and sets their mode
to `0700`. It rejects overlap with the normal Podman graph root.

Podman 5.7 documents `--root` as the image/storage root and `--runroot` as the
storage state directory. It also states that overriding `--root` or
`--storage-driver` ignores configured storage options, which is why the mount
program must be supplied explicitly with `--storage-opt`. This mechanism does
not require a new `storage.conf`, a store migration, or `podman system reset`.
The runner also clears remote-connection selectors for its Podman calls so a
configured remote service cannot accidentally receive local graph-root flags.

The preferred probe accepts the store only when Podman reports all of the
following:

```text
rootless=true
GraphRoot=the requested dedicated graph root
RunRoot=the requested dedicated run root
GraphDriverName=overlay
Supports shifting=true
Native Overlay Diff=false
```

Successful full verification writes a versioned, mode-`0600` marker in the
private project data directory. Runtime commands may use that marker only when
its backend, graphroot, and resolved mount-program path still match, the image
can be inspected through the dedicated global options, and the kernel does not
expose an active SELinux filesystem. This avoids repeated `podman info` calls
for every simulation. `build` and `storage` always perform the complete probe;
any missing, malformed, stale, or unsafe marker also returns to the complete
probe and normal fallback policy.

If the executable is absent, directory checks fail, Podman rejects the store,
the roots do not match exactly, or shifting is not supported, automatic mode
falls back to the normal rootless store. Podman's storage manual requires
explicitly correct SELinux labels for a relocated graphroot. Because v0.1 does
not run `semanage`, `restorecon`, disable labels, or alter host configuration,
it conservatively selects the normal-store fallback when Podman reports SELinux
enabled. A future release can narrow this condition after a portable existing-
label verification is validated. The fallback is rejected if Podman
reports that it is rootful. `LTSPICE_STORAGE_BACKEND=dedicated` and `normal`
exist for diagnosis and deterministic testing; normal users do not need them.

An image is local to one graph root. A build targets only the selected backend.
An image found in the other backend is reported but is never copied, migrated,
retagged, overwritten, or deleted. Until a dedicated image has been built, an
existing normal-store `localhost/ltspice-linux:26.0.2` remains a valid runtime
reference.

## Identity and direct output

Every runtime container uses:

```text
--userns=keep-id:uid=1000,gid=1000
```

Here 1000 is the fixed UID/GID of the **image's** `ltspice` account. It is not an
assumption about the host UID. Podman's `uid=` and `gid=` keep-id options map the
invoking host identity to those specified container IDs. Thus a host user such
as UID 4242 is still internal UID 1000, and direct writes to a bind mount remain
owned by host UID 4242.

Measured ownership behavior was:

```text
default rootless + internal UID 1000:
    bind write failed

default rootless + container root:
    bind write succeeded
    host ownership correct

keep-id + internal UID 1000:
    bind write succeeded
    host ownership correct
```

The second option works because rootless namespace root maps to the invoking
host user, but it would run Wine as namespace root and discard the image's
non-root boundary. The project therefore retains explicit keep-id and internal
UID 1000. It does not use `:U`, recursive `chown`, privileged containers, or
rootful Podman.

The deck directory remains a direct read-write bind mount because LTspice emits
the log, RAW data, and measurement database beside the deck. Separating a
read-only input mount from output would require staging or changing LTspice's
file layout; the former duplicates large output I/O and the latter is not yet a
verified interface. Only the selected deck directory is exposed. Runtime
containers also use `--network=none`, `--cap-drop=all`, and
`--security-opt=no-new-privileges`; the RC integration test passed with all
three controls.

## Original storage symptom and exact cause

The new image appeared almost twice as large as its visible filesystem:

```text
ltspice-linux reported size:  approximately 4.51 GB
visible root filesystem:      approximately 2.34 GB
```

The measured accounting was:

```text
Debian base:                        81,049,600 bytes
original collapsed LTspice layer:  2,212,170,752 bytes
UID/GID-remapped copy:             about 2,212,177,376 bytes
Podman reported total:             4,505,397,728 bytes
```

The old and new visible root filesystems differed by only about 4 KiB. The
extra 2.21 GB was not application content. Its cause was:

```text
rootless native OverlayFS
+ modified UID/GID mapping from keep-id
+ Supports shifting=false
= persistent ownership-remapped layer copy
```

Containers/storage cached that mapping-specific layer after the first
container creation. It survived the ephemeral container because it is a layer
cache, and Podman's image/storage accounting included it even though walking the
image root filesystem showed only one copy of the files. Removing an ephemeral
container was therefore not expected to reclaim it. The investigation did not
delete the cache merely to demonstrate reclamation; exact layer association and
the isolated-image experiments were sufficient, and preserving the working
store was the safety priority.

### Why `--layers=false` was not the cause

Controlled small-image builds with and without conventional build layers both
created mapping-specific physical data under native OverlayFS keep-id. Disabling
layers collapsed build changes into one large visible layer; it did not create
the remapped duplicate. Conventional layering can make remapped data appear as
shared or intermediate storage, so the final tagged image's displayed size is
smaller even while the store pays the mapping cost. Switching back to layered
builds improves reuse and accounting visibility, but does not remove the native
keep-id duplication.

The older `vdmos-ltspice:26.0.2` runner also used `--userns=keep-id`. Its
approximately 2.56 GB displayed size reflected conventional/shared layers, not
avoidance of remapping. This is a containers/storage accounting distinction,
not a defect in either runner.

## Machine-specific performance evidence

The investigation environment was:

```text
Podman:          5.7.0
OCI runtime:     crun 1.21
kernel:          WSL2 6.18.33.2
backing fs:      ext4
normal driver:   native OverlayFS
```

Startup results:

```text
current-image first remap component:  about 2.94 s
warm native keep-id empty start:      median about 0.81 s
warm default namespace empty start:   median about 0.60 s
```

The 2.94 seconds is a one-time mapping/cache component on that warm machine,
not the time needed to copy 2.21 GB from cold storage and not an LTspice solver
penalty. The approximately 0.21-second warm difference combines Podman,
namespace, and measurement noise.

A tiny RC transient showed:

```text
end-to-end median:       about 3.92 s
LTspice reported solve:  about 0.201 s
```

Tiny regression runs are therefore dominated by Podman, Xvfb, Wine, and
LTspice initialization. The runner now resolves the image ID once per
invocation. A future batch optimization should keep one container/Xvfb/Wine
session alive for multiple decks, but that is a separate lifecycle and
failure-isolation change and is intentionally deferred from v0.1 Checkpoint A.

A medium case producing approximately 111 MB of RAW data measured:

```text
direct native + keep-id:
    median end-to-end:       about 11.72 s
    median LTspice reported: about 9.697 s

staged then copied:
    median end-to-end:       about 11.52 s
    median LTspice reported: about 9.523 s
```

That small difference is within normal WSL timing variation and does not show
that staging is faster. Staging necessarily writes the RAW internally and then
reads and writes it again during export. Its I/O amplification grows with
500 MB, 1 GB, or multi-GB RAW files, so the project keeps direct bind output.

Provenance currently hashes RAW output, which adds one complete sequential read
after LTspice closes the file. Correctness is retained for v0.1. If very large
batch workloads make this cost material, a future explicit interface such as
`--raw-hash=sha256|none` could trade audit strength for speed; hashing will not
be weakened silently.

## Isolated fuse-overlayfs evidence

An isolated tiny-image experiment measured:

```text
native OverlayFS:
    77.9 MB reported image -> about 171.3 MB physical
    Supports shifting=false

fuse-overlayfs:
    77.9 MB reported image -> about 85.8 MB physical
    Supports shifting=true
```

Small disposable write tests were approximately 0.86--0.95 seconds on native
OverlayFS and 0.71--0.82 seconds on fuse-overlayfs in this WSL environment.
Those runs verify that fuse-overlayfs is viable here; they do **not** establish
that FUSE is globally faster. FUSE adds userspace filesystem work and results
depend on kernel, backing filesystem, cache state, workload, and
fuse-overlayfs version. LTspice numerical solving is mainly CPU/memory work;
RAW serialization is the part most likely to expose filesystem differences.
The direct bind-mounted output path is not stored in the overlay graph, which
limits this risk for the important large-output path.

The controlled Checkpoint B build confirmed this prediction. The layered
dedicated image reports 2,471,527,223 bytes, and the complete graphroot measured
2,453,135,160 bytes through `podman unshare du` before its first runtime
container. The normal native store reports 4,505,397,728 bytes for the earlier
image and its keep-id mapping-specific storage.

### Checkpoint A mechanism validation

The implementation was also tested with Podman 5.7.0 using a uniquely named
store, a locally exported Debian `bookworm-slim` archive, and a tiny derived
image whose process ran as UID/GID 1000. The runner's actual `storage` command
and the exact global options above reported the requested roots,
`rootless=true`, `overlay`, `Supports shifting=true`, and
`Native Overlay Diff=false`. The image built, ran with all production security
flags, wrote directly through a bind mount, and produced:

```text
container identity: 1000:1000
host ownership:     invoking host UID/GID
reported image:     77.9 MB
physical graphroot: 75,252,006 bytes on this run
warm keep-id run:   1.25 s
```

The normal store could not see the smoke image, and the dedicated store could
not see either protected LTspice image. A second keep-id run left the physical
graphroot byte count unchanged. The test removed exactly its four recorded
image IDs, verified no images, containers, or volumes remained, and removed
only its two recorded test roots. Both protected normal-store LTspice image IDs
were unchanged afterward.

### Checkpoint B LTspice validation

One and only one LTspice build attempt was made after recording the protected
normal-store IDs, empty dedicated-store state, capacity, installer file type,
and installer SHA-256. It succeeded with:

```text
image ID:             669897b1e34e2897ceb2ff80033f389e6fa97eff87a6ba4985eee175fbcb9986
reported image size:  2,471,527,223 bytes
physical graphroot:   2,453,135,160 bytes before first keep-id run
```

The first keep-id version container increased physical graphroot allocation by
only 12,288 bytes, from 2,453,135,160 to 2,453,147,448 bytes. There was no
approximately 2.2 GB ownership-remapped copy. The configured and runtime
identity remained `ltspice`, UID/GID 1000. Version, executable hash, installer
hash, Wine version, and base digest matched the normal-store reference.

The dedicated integration suite passed version reporting, RC simulation,
direct-output host ownership, measurement-database provenance, missing-model
failure detection, mixed batch behavior, and LTspice/ngspice/analytic RC
agreement. It completed in 39.98 seconds on this machine.

A disposable uncompressed direct-output fixture produced a 348,890,431-byte
RAW file. Three samples before runtime backend caching showed that the
simulator itself was already comparable while redundant backend inspection
added constant orchestration time:

```text
                         end-to-end median    LTspice median
dedicated, full probe          36.49 s             28.098 s
normal native                  33.60 s             27.739 s
```

After adding the verified-backend runtime marker described above, three new
dedicated samples measured:

```text
dedicated, cached probe        32.29 s             27.687 s
```

Warm version-only startup medians were 2.83 seconds for cached dedicated fuse
and 3.78 seconds for explicit normal fallback. These results do not establish
that fuse-overlayfs is universally faster. They show on this machine that the
dedicated architecture does not materially regress LTspice solving or direct
large-RAW output, and that avoiding repeated backend inspection matters more
than the storage driver for short invocations.

The full integration suite was repeated through the cached runtime path and
again passed, with end-to-end time reduced from 39.98 to 24.73 seconds.

## Design rationale and tradeoffs

| Design | Storage | Startup | Large RAW path | Identity/security | User configuration |
| --- | --- | --- | --- | --- | --- |
| Dedicated fuse + keep-id | One expected image copy | No native remap-copy creation; normal warm orchestration remains | Direct bind write | Wine non-root; host ownership correct | Optional `fuse-overlayfs` package only |
| Normal native + keep-id | About one extra remapped application-layer copy when shifting is false | One-time remap creation; small warm overhead | Direct bind write | Same correct identity model | None |
| Stage/copy | Can avoid keep-id if namespace root brokers files | Adds copy/export phase | Extra full RAW read and write | More code and a privileged-in-namespace broker | None |
| Run Wine as namespace root | Avoids the internal-UID bind failure | Simple | Direct bind write | Weaker internal boundary | None |

The selected order is therefore:

```text
dedicated project fuse-overlayfs store
        -> automatic fallback
normal rootless native-overlay store + keep-id
```

It avoids forcing a global Podman storage migration, keeps correct direct I/O
and ownership, works when the optional helper is absent, and contains storage
policy inside the runner. It deliberately rejects recursive host `chown`,
rootful Podman, privileged containers, namespace-root Wine, and staging large
RAW artifacts.

CI needs rootless Podman, a usable user namespace/subuid setup, and enough
storage. A CI image may install fuse-overlayfs for the preferred backend; if it
does not, the supported normal-store fallback remains deterministic. The design
does not rely on host UID 1000.

## Upstream references

These links describe upstream behavior; all numbers above are project-machine
measurements.

- [Podman 5.7 global options](https://docs.podman.io/en/v5.7.0/markdown/podman.1.html)
  documents `--root`, `--runroot`, `--storage-driver`, `--storage-opt`, and XDG
  defaults.
- [Podman 5.7 run documentation](https://docs.podman.io/en/v5.7.0/markdown/podman-run.1.html)
  documents explicit keep-id UID/GID mapping and writable rootless bind mounts.
- [Podman storage-driver performance guidance](https://github.com/containers/podman/blob/main/docs/tutorials/performance.md#choosing-a-storage-driver)
  compares native overlay and fuse-overlayfs at a general level.
- [containers-storage configuration manual](https://github.com/containers/storage/blob/main/docs/containers-storage.conf.5.md)
  defines graphroot, rootless paths, drivers, and configuration precedence.
- [fuse-overlayfs documentation](https://github.com/containers/fuse-overlayfs)
  describes rootless use and dynamic UID/GID shifting.
- [Podman discussion 24458](https://github.com/containers/podman/discussions/24458)
  shows an upstream keep-id ID-mapped-copy failure resolved with
  fuse-overlayfs.
- [Podman discussion 26205](https://github.com/containers/podman/discussions/26205)
  discusses the mapping-specific layer cache and its storage/inode effects.

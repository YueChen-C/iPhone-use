# Native DDI management (experimental)

DDI lifecycle management is separate from touch. Neither background input
preparation nor HTTP/MCP touch requests invoke the installer or offline CLI. The app does not bundle Apple images,
run Python, or invoke a third-party mounting tool.

## USB setup from the phone overlay

When USB is explicitly selected and the original screen is present, a missing
DDI or typed unavailable HID-service/surface state offers **Enable USB control…**.
An unavailable service alone does not diagnose a DDI problem. Trust, identity,
host, display and other failures retain their separate instructions.

Clicking **Enable USB control…** runs setup in the same card: inspect → download
(bytes and percentage) → verify → uninstall an older/different DDI if needed →
install → verify the mounted image → verify USB control. Cached images skip the
download. Device operations show activity without a fabricated percentage.
USB control is reported ready
only when the input session is independently ready; input is never replayed.
No confirmation sheet or Plan & Review window opens.

The isolated installer binds the exact trusted physical USB device, rechecks
its product and OS build, validates the app-pinned cache and verifies the
mounted image by build/version/signature. An exact match is reused. A single
identifiable, different personalized image is unmounted after candidate preflight;
its removal must be confirmed independently before the pinned image is mounted.
Ambiguous images are left in place. Same-device USB workers and the installation
child cannot overlap; other devices keep their own sessions. Offline replacement
and recovery with explicitly staged bundles remain separate.

The installer does not upgrade iOS, erase user data or enable Developer Mode.
Keep the device connected, with internet access and about 60 MB of free space
on the Mac. The card allows cancellation during download and cache preparation.
Once the native installer starts it is not forcibly interrupted by switching views
or backends; stale callbacks do not reselect USB. A failure after unmount can
leave the slot empty. No device operation is automatically retried and no old
image is automatically restored. An explicit setup retry reads the current
state again before doing any device work.

Downloads live in `~/Library/Caches/iPhoneUse/DDI/`. Native URLSession tries the
pinned Gitee `DDI-27B52` release attachment, then the exact upstream GitHub
revision's raw payload files if necessary. Both paths verify independent
embedded SHA256 pins and perform product-specific DDI preflight. A verified
download does not authenticate Apple provenance or grant distribution rights.

## Desktop plan and review

The local **iPhone Use → DDI Plan & Review (Experimental)** menu opens a native
window for an exact full USB UDID, read-only inspection, candidate/baseline bundle
and receipt pickers, a new transaction directory, opening an existing journal,
and **Find pending recovery** discovery.
Creating a plan invokes the same application's `ddi plan` entry in an isolated
child. Hashing and staging stay off the AppKit/video thread. It shows the complete
JSON review including current/candidate/baseline versions, sources, digests,
device/OS identity, plan hash and phase. Local output is private and bounded.

The window has **no mount/restore action** and its request type can construct only
`inspect`, `plan`, `status` or `recovery`. Copyable status/apply/restore commands quote local
paths and are text only, not shell execution or a mount authorization. Both
mutation templates are commented out so pasting the copied text cannot apply and
restore as an accidental batch; explicitly select/uncomment only the intended
operation after reviewing the plan. Close all
input owners cleanly, review the exact plan and source-risk warning, then use the
offline CLI below. The running GUI's lifetime lease is never bypassed. Existing
transactions can be opened even without input preparation; failed/pending phases
are not automatically retried. If an interrupted transaction's global pending
barrier blocks a fresh GUI start, run local `ddi recovery` to find the recorded
transaction before reviewing `ddi status` and explicitly choosing `ddi restore`;
the review window never bypasses that startup barrier. Recovery discovery offers
only a status command and a commented restore template, never an apply template.
This window is plan/review only, not a mount/restore control. Product-native CLI
cycle and one interrupted-mount hardware acceptance are recorded below; neither
authenticates source provenance. Interactive window validation still requires an
unlocked desktop.

## Available read-only commands

Run the app's executable directly; no running GUI is required:

```sh
iphone-use ddi devices
iphone-use ddi inspect FULL_USB_UDID
iphone-use ddi preflight /absolute/DDI.bundle /absolute/source-receipt.json iPhone13,2
iphone-use ddi recovery
```

`recovery` only discovers the fixed per-user pending record. It works without an
input or management lease, including while a management owner is live or a pending
barrier prevents GUI/MCP startup. It does not create the control directory, clear
the barrier, inspect a phone, validate transaction snapshots, authorize a restore,
or execute returned arguments. A private, user-owned regular record is read
without symlink components and with a 16 KiB limit; an unsafe or malformed record
is an error, not a report that recovery is unnecessary. No pending record returns
`recoveryPending: false`. A valid record returns its literal transaction path,
plan hash, and `statusArguments` / `restoreArguments` arrays. Both
`transactionValidated` and `restoreAuthorized` remain `false`. Review the journal
and sources, close owners cleanly, and explicitly authorize restoration separately.
Never delete the pending file to make input start.

`inspect` uses the Apple-installed MobileDevice framework on arm64. Compatibility
is determined at runtime: the required device-list/session symbols must be present,
the exact trusted USB device must return valid product/build metadata, and the
mounted-image query must return a valid reply. The installed framework build is
reported for diagnostics; it is not an allowlist. Mount and unmount were hardware-
verified on macOS 26 (`1827.100.17.100.1`) and macOS 27.0
(`1860.2.5.100.2`). On macOS 27 (2026-12-11), setup unmounted the host's
auto-mounted image, mounted the pinned `27B52` / `651.32` image, and verified the
readback and HID readiness; a second run reported `alreadyInstalled`. Mutation
requires the corresponding operation symbol and a successful independent readback.
An unsupported or malformed reply fails closed; the isolated operation deadline
and recovery barrier handle an interrupted private-framework call. It selects exactly one
already-trusted USB device by its full physical UDID, reads product/build information
and mounted-image metadata, and exits. It does not pair a device, acquire a touch
usage assertion, prepare input, or change the mounted image. Names, prefixes,
CoreDevice UUIDs and first-device fallback are not accepted. Failure to parse a
reply is an error, not an empty mount list. This isolated CLI has a 30-second
process deadline.

`devices` is read-only enumeration: it lists attached USB iOS devices and their
canonical full UDIDs (40 hexadecimal digits, or `8-16` hyphenated) without
subscribing, starting a session, pairing, reading mounted images, or sending input.
The app uses it to resolve its app-level screen identity to a physical USB UDID.
macOS 27 publishes iOS screen-capture devices with an opaque CoreMediaIO UUID as
`AVCaptureDevice.uniqueID` instead of the UDID older releases used. Native DDI and
CoreDevice calls still require the exact UDID, so the app resolves the opaque
capture UUID using a frame comparison against an independent screenshot of the
pinned USB phone. Verified bindings are persisted in
`~/Library/Application Support/iPhoneUse/usb-physical-identities.json` (0600,
bounded) for later multi-device sessions. A detached UUID keeps its binding and
cannot switch to the remaining phone.

`ddi product-version FULL_USB_UDID` reads `ProductVersion` from an already trusted
USB phone in a bounded child. USB admission uses that query. The mounted-image
inspection and mutation commands retain separate ABI validation.

`preflight` is offline and has a 120-second process deadline. It requires a local
source receipt pinned independently of the bundle. All SHA256 values are lowercase
hexadecimal. A receipt has this schema (replace the example hashes with values
from the independently acquired/pinned source):

```json
{
  "schemaVersion": 1,
  "kind": "third-party-mirror",
  "location": "https://example.invalid/DDI-mirror",
  "revision": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "sha256": {
    "version.plist": "SHA256",
    "Restore/BuildManifest.plist": "SHA256",
    "Restore/Image.dmg": "SHA256",
    "Restore/Image.dmg.trustcache": "SHA256"
  }
}
```

Use the manifest's actual relative payload paths, not necessarily the example
filenames. The receipt must cover exactly the two metadata files and every
referenced image/trustcache file. Supported source kinds are `third-party-mirror`
(HTTPS URL and full 40-character commit) and `apple-installed` (local file URL
and installed source version). These are user-supplied provenance descriptions,
not authenticated assertions. A mirror is never labeled as a direct Apple CDN
download.

The preflight checks:

- Bounded, regular files opened without symlink components; relative component
  paths cannot contain traversal, absolute paths, backslashes or empty segments.
- Exact external SHA256 pins for both plists and every referenced payload.
- Bounded BuildManifest/version plists with matching build, iOS platform, a
  CoreDevice version, and an identity matching the supplied product type.
- Only the target product's verified `PersonalizedDMG` and `LoadableTrustCache`
  component dialect; its referenced payloads are streamed through SHA384 and
  compared against each matching identity's manifest digest. Conflicting matching
  identity digests are rejected. Unrelated products' legacy SHA1 identities and
  the alternative Cryptex variant are explicitly out of scope, not validated.
  `validationScope`, `compatibleIdentities` and `ignoredIdentities` expose this
  boundary; this is not whole-bundle or alternative-variant acceptance.
- File size/change checks during reads. Images are hashed in bounded chunks,
  never loaded whole into the GUI or processed on the video hot path.

Success reports `integrityVerified: true`, but always reports
`provenanceVerified: false`, `mountAuthorized: false`,
`deviceCompatibilityVerified: false` and `deviceMutation: false`. It is a
point-in-time integrity report for a manually supplied product type, **not** an
Apple signature check, device-bound mount authorization, or proof that HID works.
Editing a bundle after preflight invalidates that report. Do not generate a
receipt from an untrusted bundle and treat the matching hashes as authentication.

Output is one JSON object on stdout. Usage/identity/path syntax errors exit 64;
inspection/integrity/runtime failures exit 70 with JSON on stderr. Reaching the
process deadline terminates the CLI rather than retrying a device operation.

## Offline transaction commands (experimental; bounded hardware acceptance)

No network endpoint accepts a DDI path. The local transaction interface is:

```sh
iphone-use ddi plan FULL_USB_UDID /absolute/candidate /absolute/candidate-receipt.json /absolute/baseline /absolute/baseline-receipt.json /absolute/NEW_TRANSACTION
iphone-use ddi status /absolute/NEW_TRANSACTION
iphone-use ddi apply /absolute/NEW_TRANSACTION --confirm PLAN_SHA256 --acknowledge-source-risk
iphone-use ddi restore /absolute/NEW_TRANSACTION --confirm PLAN_SHA256 --acknowledge-source-risk
```

`plan` is non-mutating on the phone. It independently inspects the exact trusted
USB device and requires the supplied baseline to match the mounted personalized
image's build, CoreDevice version and 48-byte image signature. It validates both
receipts and copies just their pinned metadata/payloads into new private local
snapshots, streams and revalidates the copies, and fsyncs files/directories before
writing a plan and journal. The existing directory must not be reused. Treat the
output as sensitive: it contains physical device identity and local paths.

`apply` and `restore` require all app/input owners to be **cleanly stopped first**.
Finish/cancel the active gesture and confirm release before quitting the GUI.
Stop other MCP/AX sessions through their owning tasks; the CLI never kills them.
Every non-`ddi` entry takes a shared process lease before dispatch: GUI, USB touch
worker, MCP forwarding, AX listener/worker and capture-identity screenshot helper.
The lease is retained for that process's lifetime. This closes the admission race
where a new helper could start after the legacy-process scan. The fixed private
per-user control directory is not configurable through MCP/environment state paths.
Offline replacement/restore requires an exclusive lease and also refuses
any other running `iphone-use` process, covering older binaries that do not take
the lease. This is intentionally conservative: idle legacy MCP/AX processes block
mutation as well. It is not a claim that arbitrary old binaries participate in
the new lock or that process exit proves a prior touch release. If an input owner
crashed with an unconfirmed release, stop and resolve it before managing images.

The exact plan SHA256 plus `--acknowledge-source-risk` is a local, explicit
research authorization for the plan's source descriptions, candidate, baseline,
device/OS and current signature. It is **not authenticated Apple provenance**, a
signature/license approval or a general production source-policy clearance. The
CLI accepts no standalone unmount/mount commands and does not retry `apply` after
it has started; an uncertain result requires inspection and explicit recovery.

Before mutation it verifies the snapshots and current identity/mounted state,
then fsyncs a persistent pending-input barrier and each journal intent/result:

```text
preflight -> authorized -> unmounting -> unmounted -> mounting -> mounted
          -> independentlyVerified
restoreAuthorized -> restoreUnmounting -> restoreUnmounted -> restoring
                  -> restoreMounted -> restored
```

Native calls use the Apple-installed framework and check operation symbols plus
fresh mounted metadata at runtime. Host build strings are diagnostics only. Unmount
and mount are independently checked through fresh mounted metadata; a zero return alone cannot
clear the pending barrier. Error/timeout/crash leaves its actual last attempted
phase available through `status`; no automatic restore, contact replay or input
restart occurs. The fixed `~/Library/Application Support/iPhoneUse/DDIControl/`
barrier survives the mutating process and blocks every new non-`ddi` start until the
recorded transaction verifies successfully. Do not delete pending/lock files to
bypass it. For a corrupted candidate, recovery still permits the validated
baseline; corrupted baseline bytes stop recovery before device mutation. A crash
after verified restoration but before barrier removal can be finalized by the
same explicit restore command without remounting.

Before status, apply or restore can use a journal, its ordered events must begin
with `preflight` and follow the apply/recovery transitions above. An error may
repeat only the last persisted phase; forward progress after an uncertain error
requires explicit `restoreAuthorized`. A regressed, skipped or reordered phase is
refused before device inspection, pending-barrier writes or cleanup. This is
structural consistency, not tamper authentication: a user able to rewrite the
entire journal can still fabricate a valid history. Do not edit recovery records.

`plan` has a 240-second process deadline and mutation has a 300-second deadline.
All phases and errors remain local, not in the public PR. A single per-user
offline barrier intentionally blocks all new app input, not just one device.
No DDI payloads or host frameworks are installed into the host system.

### Evidence boundary / remaining work

`scripts/check-ddi-recovery.sh` is a separate opt-in native process check (also
run in CI), not part of every local `swift test`. It compiles the production
transaction/store/lease sources with a file-backed fake device. Six owned child
processes are killed at persisted apply/restore boundaries, including before and
after a mount result and before verified barrier cleanup. Fresh processes must
observe pending recovery, reject input and apply replay, explicitly restore the
baseline, then admit input. Cleanup after verified restore must not remount.
One case deletes the candidate before recovery. An optional new output directory
retains synthetic fixtures and literal child stdout/stderr/exit statuses:

```sh
scripts/check-ddi-recovery.sh /absolute/NEW_CHECK_OUTPUT
```

This native process matrix passed locally without a phone, the global DDI barrier,
Python or a third-party mounter. It is not a hardware-native-call interruption or
power-loss durability test, and source rollback does not undo device operations.

Focused injected-device tests execute the whole apply/restore engine, ambiguous
mount, wrong identity/signature, corrupt snapshots, durable-write failure,
independent readback, no-replay and persistent input-barrier behavior. The earlier
real plan correctly refused mutation while other app/MCP/AX owners were live.

The product-native hardware cycle and one in-call interruption passed on
2026-11-15 after explicit user-authorized closure of the idle legacy MCP and
confirmed release/normal shutdown of the owned application. The unchanged native
executable applied 16B40 / 397.24 from a 27B52 / 651.32 baseline, independently
read back the older image, and restored the exact baseline build/version/signature.
The old-image worker refused its unavailable HID service without input; the
restored-image worker reported touch/keyboard readiness and clean release.

A separate native plan was interrupted with SIGTERM while a process sample
showed `AMDeviceMountPersonalizedBundle` and the journal persisted `mounting`.
The device later reported the old candidate mounted: process termination did not
prove cancellation. Recovery discovery retained the exact plan, and new GUI/MCP/
USB worker processes all exited 78 under the persistent barrier. Explicit native
restore reached `restored`, cleared pending, and reproduced the original inspection
JSON byte for byte. Explicit app restart followed by USB taps had reviewed screen
results with Bluetooth disabled. See [the scoped acceptance record](USB_TOUCH_ACCEPTANCE.md#product-native-ddi-hardware-acceptance--2026-11-15).

This is not power-loss/physical-unplug recovery, hardware interruption coverage
of every apply/restore phase, authenticated source policy, interactive plan-window
acceptance, or crash-time touch release proof. The plan/review-only window does
not replace offline management. Source rollback does not restore a phone's DDI
or clear a recovery barrier.

The current fixed newer experimental image came from a pinned third-party mirror,
not a direct Apple CDN acquisition. License/source-policy review remains deferred;
successful preflight is not distribution clearance or permission to mount it.

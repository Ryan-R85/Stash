# Stash

## [Install Stash or Stash Lite](https://ryan-r85.github.io/Stash/)

Pick one or both, choose your org, log in and click Install. No CLI needed.

To take it out of an org, see [Uninstall](https://ryan-r85.github.io/Stash/help.html#uninstall).

Drag and drop file uploader for Salesforce. Works for guest users on Experience Cloud, on record and app pages, and inside Screen Flows. Limits, file types, target objects and file renaming are enforced on the server.

## What's in it

| Piece | Purpose |
|---|---|
| `stashUploader` (LWC) | The uploader UI. Experience pages, record/app/home pages, Screen Flow |
| `Stash_Profile__mdt` | Admin rules: max files, max size, extensions, allowed objects, file name template |
| `Stash_Session__c` | Server record of each upload session (internal, guests can't see it) |
| `StashVersionTrigger` | Renames files and enforces the rules on every upload |
| `StashController` | Creates sessions, lists and removes files |
| `Stash: Attach Uploads to Record` | Flow action: attach a session's files to a record created later |
| `StashSessionCleanup` | Nightly cleanup of expired sessions, and of abandoned files once their wait is over |
| `StashService` | All the logic behind the other classes, and the trigger. Guests have no access to it |

## Profiles (per site / per object)

One Stash Profile record per use case. Pick it with the component's **Stash profile** property. Blank = the site's API name, then `Default`.

```
bash scripts/new-profile.sh Case_Uploads Case
bash scripts/new-profile.sh Case_Uploads Case 50 100 "pdf,png,jpg" "{record.Name}_{index}_{original}"
```

`Project_Uploads` and `Project_User_Story_Uploads` are listed in `.forceignore`, so the CLI skips them. Use another name, or remove them from that file.

Arguments: name, objects (comma list), max files, max MB, extensions, name template, org alias.

## Renaming files (backend variables)

Set **File Name Template** on the profile. Renaming happens on the server, so visitors can't bypass it. The extension is always kept.

| Token | Value |
|---|---|
| `{original}` | The uploaded file's name without extension |
| `{index}` | 1, 2, 3 ... per target record (or session) |
| `{date}` `{time}` `{datetime}` | `2026-12-07`, `142530`, `20261207-142530` |
| `{record.Field__c}` | Any field on the target record, read server-side |
| `{var.Key}` | A value passed from the page or flow in **File name variables**: `Key=Value;Key2=Value2` |

Examples: `{record.Name}_{index}_{original}` gives `Apollo_1_scan.pdf`. `{var.Region}-{date}` gives `West-2026-12-07-1.pdf`. A template with no `{index}` or `{original}` gets `-N` added so files never collide.

## Large files

Stash uses Salesforce's native uploader underneath, so large files work up to Salesforce's own site limit (128 MB on the my.site.com URL, 500 MB on a custom domain). The profile's Max File Size can only lower that.

## Setup

1. Setup > Salesforce Files > General Settings: turn on **Allow site guest users to upload files**.
2. Deploy: `sf project deploy start --source-dir force-app --target-org <alias>`. Or use the install link, with no CLI (see the link at the top).
3. Guest profile (Experience site > Workspaces > Administration > Pages > Go to Force.com > Public Access Settings):
   - Apex Class Access: `StashController`, `StashAttachAction`
   - Field-Level Security: `Content Version` > `Stash Token`: Read and Edit
   - Flow Access: your flow, if used
4. Create profiles with `scripts/new-profile.sh`.
5. Add **Stash Uploader** in Experience Builder (or a record page, or a Screen Flow) and publish. On a record page, first add the object to the profile's **Allowed Objects**. The Default profile allows none, so it shows "This record cannot accept uploads."
6. Schedule the nightly cleanup: Setup > Apex Classes > Schedule Apex, pick `StashSessionCleanup`, daily at 3 AM. Or run `System.schedule('Stash session cleanup', '0 0 3 * * ?', new StashSessionCleanup());`

## Upgrading an org that has the older classes

Stash used to have many small classes. They are now four: `StashController`, `StashService`, `StashAttachAction` and `StashSessionCleanup`. After deploying, remove the old ones:

`sf project deploy start --manifest legacy-cleanup/merged-classes/package.xml --post-destructive-changes legacy-cleanup/merged-classes/destructiveChanges.xml --target-org <alias>`

## Making a new version (for the maintainer)

Actions > **Build installer** > Run workflow. Enter a version such as `1.0.0`. It builds packages of Stash and Stash Lite and updates the [install page](https://ryan-r85.github.io/Stash/).

Every version is a full release that sandboxes and production can both install. Test it in a sandbox before production. A release needs 75% test coverage, and its version number cannot be used again.

One-time setup:

1. Settings > Pages > Source: **GitHub Actions**. Then run Actions > **Publish install page** once.
2. In the Salesforce org that will own the packages: Setup > Dev Hub. Turn on **Enable Dev Hub** and **Unlocked Packages**. Use an org you keep for good.
3. In that org, create a login for GitHub. No CLI is needed.
   - Setup > External Client App Manager > New External Client App. Name it `Stash builds` and enable OAuth with the callback `https://login.salesforce.com/services/oauth2/success` and the scope **Manage user data via APIs (api)**.
   - Turn on **Client Credentials Flow**. In the app's policies, turn it on there too and set **Run As** to a user who can create packages.
   - In this repository's Settings > Secrets and variables > Actions, add `DEVHUB_URL` (your My Domain address, like `https://mycompany.my.salesforce.com`), `DEVHUB_CLIENT_ID` and `DEVHUB_CLIENT_SECRET`.
4. Create a fine-grained GitHub token with read-only **Contents** access to Stash-Lite only. Add it as `STASH_LITE_TOKEN`.

## Security and compliance

See [COMPLIANCE.md](COMPLIANCE.md) for how Stash maps to SOC 2, HIPAA and ISO 27001, and [SECURITY.md](SECURITY.md) to report a problem.

## Security notes

- Limits come from custom metadata only. The browser never sets them.
- No guest sharing rule is required. The object must be in the profile's Allowed Objects and the record must exist, but the guest is never shown the record. Anyone who knows a record Id of an allowed object can add files to it, up to the limit. Keep Allowed Objects narrow and Max Files sensible.
- Templates can read any field on the target record, and the result is shown to the visitor as the file name. Don't put sensitive fields in a template.
- `StashService.REQUIRE_TOKEN_FOR_GUESTS` rejects guest uploads that don't come through Stash. It's on by default, so other guest uploads in the org (Flows, OmniStudio and so on) are refused once Stash is deployed. Set it to `false` first if any must keep working. Files with a Stash Lite ticket are let through.

## Updates in this version

- **Files are tracked in `Stash_File__c`.** Guests cannot read Salesforce Files, so the trigger records every upload (document Id, name, size, extension) and the uploader reads those records for its list, count and limits. Records are deleted with their session.
- **Limits are per session.** Reloading the page starts a fresh count. The session is remembered for the browser tab, so a re-render keeps the file list.
- **Show debug panel** (component checkbox, off by default) turns on the event log, Run diagnostics and full error text. Before going live also set `debugErrors = false` in `StashController`.
- **Custom CSS** property: add your own rules, or override variables such as `.cu { --cu-accent: #0b5cab; --cu-radius: 12px; --cu-bg: #fff; --cu-font: inherit; }`.
- **Permission sets:** `Stash_Guest_Access` (assign to the site's guest user: Apex classes plus Edit on `Content Version > Stash Token`) and `Stash_Admin` (for testing from the CLI).
- Publish the Experience Cloud site after every deploy that changes Apex or the component.

## Page layouts and tabs

Layouts for Stash Session (with a Files related list), Stash File and Stash Profile (including Allowed Sites) are in `layouts/`. Tabs for Stash Sessions and Stash Files are in `tabs/` and shown to anyone with the `Stash_Admin` permission set. Set **Allowed Sites** on each profile to the site API name(s) that should use it.

# Stash, Stash Lite and SOC 2, HIPAA and ISO 27001

**Stash is not certified, and no app can be on its own.** SOC 2 and ISO 27001 are audits of an organization. HIPAA has no official certification, and it applies to the organization that handles the health data. This page shows which safeguards Stash provides, which ones you must turn on, and what is still open. It is a self-assessment (December 2026), not an audit report or legal advice.

Stash runs entirely inside your Salesforce org. It has no servers, sends no data anywhere else, and its maintainers cannot see your files.

## What the code does

| Safeguard | Stash | Stash Lite | SOC 2 | HIPAA (45 CFR) | ISO 27001:2022 |
|---|---|---|---|---|---|
| Uploads need an expiring session, checked on the server | Random 128-bit token | Signed ticket (HMAC-SHA256) | CC6.1 | 164.312(a)(1), (a)(2)(iii) | A.8.3, A.8.5 |
| Only listed objects accept files. Guests get no object access | Yes | Yes | CC6.1, CC6.3 | 164.312(a)(1) | A.5.15, A.8.3 |
| A secret can be required for each record | Record Key Field | No | CC6.1 | 164.312(d) | A.8.5 |
| Type, size and count limits. Script and program types always refused | Yes | Yes | CC6.8, PI1.2 | 164.312(c)(1) | A.8.7, A.8.26 |
| A trace of what happened to each file: attached, removed or deleted, by whom and when | File, Upload History and Abandoned Upload rows | Stash Lite File rows | CC7.2 | 164.312(b) | A.8.15 |
| Read-only auditor role | Stash Auditor | Stash Lite Auditor | CC6.3 | 164.308(a)(4) | A.5.3, A.8.2 |
| Files that never reach a record are deleted | After 30 days (setting) | After 3 days, when the next session starts | C1.2 | 164.310(d)(2)(i) | A.8.10 |
| Errors shown to visitors hide technical detail | Yes | Yes | CC6.1 | 164.312(a)(1) | A.8.26 |
| Code scanned on every change. Build steps pinned to exact versions | Yes | Yes | CC7.1, CC8.1 | 164.308(a)(8) | A.8.8, A.8.28, A.8.32 |

## What you must do

Without these, an auditor will find gaps whatever Stash does.

1. **HIPAA only: sign a Business Associate Addendum with Salesforce** before any health data goes in, and confirm that Files and Experience Cloud are covered by it. If someone else runs or supports your org, you may need one with them too.
2. **Encrypt files at rest with your own keys** if your risk analysis calls for it: Shield Platform Encryption, *Encrypt Files and Attachments*.
3. **Scan uploads for malware.** Neither Stash nor Salesforce Files does this. Add a scanning app from AppExchange, and don't open uploads until they are scanned.
4. **Require multi-factor login** for staff, and review who has *View All Data*, *Modify All Data*, *Customize Application* and *Query All Files*.
5. **Set the profile tightly.** Allow only the objects and file types you need. Set Session Minutes to 30 for health data. For guest uploads in Stash, set Record Key Field and Allowed Sites. Leave Show Previous Files off, because file names can identify people.
6. **Schedule `StashSessionCleanup`** nightly, run by a user with *Query All Files*. Without it nothing is deleted. Deleted files stay in the Recycle Bin for up to 15 days.
7. **Keep and review the upload records.** Stash never deletes the finished ones, so expect about 2 KB of data storage per file. HIPAA documentation is kept for six years. System administrators can still change rows, so export them, or use Shield Event Monitoring or Field Audit Trail, if you need a tamper-proof copy.
8. **Keep debugging off:** Debug Mode on Stash Lite profiles, and the debug panel on both uploaders.
9. **Write down** your risk analysis, access reviews, incident plan and supplier reviews. Auditors test these more than code.

## Still open

- **No independent test yet.** Get a penetration test before you handle regulated data.
- **Refused uploads are not logged.** Salesforce undoes the whole transaction, including any log row. Event Monitoring can fill the gap.
- **Traces cover outcomes, not every step.** There is no row for viewing or downloading a file. Use Event Monitoring for that.
- **Stash Lite's signing key is stored in the org**, in a field no permission set opens. Administrators who grant themselves access can read it.
- **File contents are not inspected.** Checks use the file extension, so a renamed file can pass.
- **Stash Lite has no per-record secret.** Anyone who has a record's id and can open the page can add files to that record. For guest uploads of health data, use Stash with a Record Key Field.
- **Both run in system mode on purpose**, because guests have no access to these objects. Each access decision is made in Apex. Code scanners flag this, and a reviewer should read `StashController` and `StashService`, or `StashLite` and `StashLiteService`.
- **File names are kept** in Upload History and Abandoned Upload rows (Stash) until you delete them. Stash Lite clears them after 3 days.
- **HIPAA may change.** A stricter Security Rule was proposed in January 2025 and is not final.

/**
 * Server-side enforcement and renaming for Stash uploads, called from StashVersionTrigger.
 * The browser can't be trusted, so token validity, file count, size and extension are all checked
 * here. A violation calls addError, which rolls back the upload.
 *
 * This handler never updates existing records (renaming happens in before insert) so it can't
 * wake up update triggers elsewhere in the org.
 */
public without sharing class StashTriggerHandler {

    /**
     * When true, any upload by a Guest user without a Stash token is rejected, so the only way
     * for guests to add files is through Stash. Set to false only if other guest uploads in this org
     * (Flows, OmniStudio, ...) must keep working.
     */
    @TestVisible private static final Boolean REQUIRE_TOKEN_FOR_GUESTS = true;

    /** What Stash Improved writes in ContentVersion.ReasonForChange on every file it creates. */
    @TestVisible private static final String IMPROVED_MARKER = 'Stash Improved upload';

    // True when the file carries a Stash Lite ticket. Stash Lite's own trigger checks that ticket and
    // refuses the file if it is not valid, so Stash leaves those files alone. The field is read by
    // name, so Stash installs and runs with or without Stash Lite in the org.
    @TestVisible
    private static Boolean hasLiteTicket(ContentVersion cv) {
        try {
            return String.isNotBlank((String) cv.get('Stash_Lite_fileupload__c'));
        } catch (Exception e) {
            return false;
        }
    }

    // True when the file carries the Stash Improved marker (set in ReasonForChange). Stash Improved is
    // an open uploader that has no Stash token, so the guest guard lets its files through. Read by name,
    // so Stash installs and runs with or without Stash Improved in the org.
    @TestVisible
    private static Boolean hasImprovedMarker(ContentVersion cv) {
        try {
            return IMPROVED_MARKER == (String) cv.get('ReasonForChange');
        } catch (Exception e) {
            return false;
        }
    }

    /**
     * Trigger entry point. Keeps the trigger file free of logic.
     */
    public static void run() {
        if (Trigger.isBefore) {
            beforeInsert(Trigger.new);
        } else {
            afterInsert(Trigger.new);
        }
    }

    /**
     * Trigger step before insert: renames files using the session's template.
     * @param rows The ContentVersion rows being inserted.
     */
    public static void beforeInsert(List<ContentVersion> rows) {
        StashRename.run(rows);
    }

    /** What the batch will write once every file is checked. */
    private class Batch {
        Map<Id, StashUploadRules.Usage> usage = new Map<Id, StashUploadRules.Usage>();
        List<ContentDocumentLink> links = new List<ContentDocumentLink>();
        List<Stash_File__c> records = new List<Stash_File__c>();
    }

    /**
     * Trigger step after insert: enforces the limits, records each accepted file, and links it to its session.
     * @param inserted The ContentVersion rows that were inserted.
     */
    public static void afterInsert(List<ContentVersion> inserted) {
        Set<String> tokens = collectTokens(inserted);
        if (tokens.isEmpty()) {
            return;
        }
        // Lock the session rows so parallel uploads cannot slip past the limits together.
        Map<String, Stash_Session__c> sessions = StashTokens.lockSessions(tokens);

        // Everything below uses the trigger's own rows. Guests cannot query file records, so a
        // re-query here would come back empty for them.
        Batch b = new Batch();
        for (ContentVersion cv : inserted) {
            if (String.isNotBlank(cv.Stash_Token_fileupload__c)) {
                checkFile(cv, sessions.get(cv.Stash_Token_fileupload__c), b);
            }
        }
        List<Stash_File__c> records = b.records;
        List<ContentDocumentLink> links = b.links;
        if (!records.isEmpty()) {
            insert as system records;
        }
        if (!links.isEmpty()) {
            insert as system links;
        }
    }

    // Tokens of the new files. A guest file with no Stash token at all is refused.
    private static Set<String> collectTokens(List<ContentVersion> inserted) {
        Boolean isGuest = UserInfo.getUserType() == 'Guest';
        Set<String> tokens = new Set<String>();
        for (ContentVersion cv : inserted) {
            if (String.isNotBlank(cv.Stash_Token_fileupload__c)) {
                tokens.add(cv.Stash_Token_fileupload__c);
            } else if (isGuest && REQUIRE_TOKEN_FOR_GUESTS && !hasLiteTicket(cv) && !hasImprovedMarker(cv)) {
                cv.addError('File uploads must use the Stash uploader.');
            }
        }
        return tokens;
    }

    private static void checkFile(ContentVersion cv, Stash_Session__c s, Batch b) {
        if (s == null || StashTokens.isExpired(s) || s.Closed__c == true) {
            cv.addError('Upload session expired. Reload the page and try again.');
            return;
        }
        if (!b.usage.containsKey(s.Id)) {
            StashUploadRules.Usage fresh = new StashUploadRules.Usage();
            fresh.count = StashSessions.countUsed(s);
            fresh.bytes = StashTokens.usedBytes(s);
            b.usage.put(s.Id, fresh);
        }
        StashUploadRules.Usage u = b.usage.get(s.Id);
        String problem = StashUploadRules.problemWith(s, cv, u);
        if (problem != null) {
            cv.addError(problem);
            return;
        }
        u.count++;
        u.bytes += cv.ContentSize == null ? 0 : cv.ContentSize;
        b.records.add(fileRecord(s, cv));
        // Files are held on the session only. They reach the target record when the visitor
        // proceeds (finalizeSession, or the Attach action). Until then they count as not attached.
        b.links.add(link(cv.ContentDocumentId, s.Id));
    }

    private static Stash_File__c fileRecord(Stash_Session__c s, ContentVersion cv) {
        String ext = StashUploadRules.extensionOf(cv);
        return new Stash_File__c(
            Session__c = s.Id,
            Document_Id__c = cv.ContentDocumentId,
            File_Name__c = String.isBlank(ext) ? cv.Title : cv.Title + '.' + ext,
            Extension__c = ext == null ? null : ext.toLowerCase(),
            Size_Bytes__c = cv.ContentSize,
            Uploaded_By__c = UserInfo.getUserId(),
            Attached__c = false
        );
    }

    private static ContentDocumentLink link(Id documentId, Id entityId) {
        return new ContentDocumentLink(
            ContentDocumentId = documentId,
            LinkedEntityId = entityId,
            ShareType = 'V'
        );
    }
}

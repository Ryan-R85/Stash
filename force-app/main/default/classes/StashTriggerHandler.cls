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
     * File types that can run code or scripts in a browser or on a desktop. They are refused for every
     * profile, even when a profile allows any type.
     */
    @TestVisible private static final Set<String> BLOCKED_EXTENSIONS = new Set<String>{
        'html', 'htm', 'xhtml', 'shtml', 'svg', 'js', 'mjs', 'exe', 'dll', 'bat', 'cmd', 'com', 'scr',
        'msi', 'sh', 'ps1', 'vbs', 'vbe', 'wsf', 'jar', 'php', 'asp', 'aspx', 'jsp', 'swf', 'hta',
        'lnk', 'apk', 'app', 'dmg', 'iso', 'reg'
    };

    /**
     * When true, any upload by a Guest user without a Stash token is rejected, so the only way
     * for guests to add files is through Stash. Set to false only if other guest uploads in this org
     * (Flows, OmniStudio, ...) must keep working.
     */
    @TestVisible private static final Boolean REQUIRE_TOKEN_FOR_GUESTS = true;

    /**
     * True when the file carries a Stash Lite ticket. Stash Lite's own trigger checks that ticket and
     * refuses the file if it is not valid, so Stash leaves those files alone. The field is read by
     * name, so Stash installs and runs with or without Stash Lite in the org.
     */
    @TestVisible
    private static Boolean hasLiteTicket(ContentVersion cv) {
        try {
            return String.isNotBlank((String) cv.get('Stash_Lite_fileupload__c'));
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

    public static void beforeInsert(List<ContentVersion> rows) {
        Set<String> tokens = tokensOf(rows);
        if (tokens.isEmpty()) {
            return;
        }
        Map<String, Stash_Session__c> sessions = loadSessions(tokens, false);
        Map<Id, Integer> used = new Map<Id, Integer>();
        Map<Id, Integer> renamed = new Map<Id, Integer>();

        for (ContentVersion cv : rows) {
            Stash_Session__c s = sessions.get(cv.Stash_Token_fileupload__c);
            if (s == null || String.isBlank(s.Name_Template__c) || isExpired(s) || s.Closed__c == true) {
                continue;
            }
            if (!used.containsKey(s.Id)) {
                used.put(s.Id, StashController.countUsed(s));
                renamed.put(s.Id, 0);
            }
            renamed.put(s.Id, renamed.get(s.Id) + 1);
            Integer index = used.get(s.Id) + renamed.get(s.Id);

            String original = cv.Title;
            if (String.isBlank(original) && String.isNotBlank(cv.PathOnClient)) {
                original = cv.PathOnClient.contains('.') ? cv.PathOnClient.substringBeforeLast('.') : cv.PathOnClient;
            }
            cv.Title = StashNaming.fileTitle(s.Name_Template__c, original, index, Datetime.now());
        }
    }

    public static void afterInsert(List<ContentVersion> inserted) {
        Boolean isGuest = UserInfo.getUserType() == 'Guest';

        Set<String> tokens = new Set<String>();
        for (ContentVersion cv : inserted) {
            if (String.isNotBlank(cv.Stash_Token_fileupload__c)) {
                tokens.add(cv.Stash_Token_fileupload__c);
            } else if (isGuest && REQUIRE_TOKEN_FOR_GUESTS && !hasLiteTicket(cv)) {
                cv.addError('File uploads must use the Stash uploader.');
            }
        }
        if (tokens.isEmpty()) {
            return;
        }
        // Lock the session rows so parallel uploads cannot slip past the limits together.
        Map<String, Stash_Session__c> sessions = loadSessions(tokens, true);

        // Everything below uses the trigger's own rows. Guests cannot query file records, so a
        // re-query here would come back empty for them.
        Map<Id, Integer> used = new Map<Id, Integer>();
        Map<Id, Integer> accepted = new Map<Id, Integer>();
        Map<Id, Decimal> bytes = new Map<Id, Decimal>();
        List<ContentDocumentLink> links = new List<ContentDocumentLink>();
        List<Stash_File__c> records = new List<Stash_File__c>();

        for (ContentVersion cv : inserted) {
            if (String.isBlank(cv.Stash_Token_fileupload__c)) {
                continue;
            }
            Stash_Session__c s = sessions.get(cv.Stash_Token_fileupload__c);

            if (s == null || isExpired(s) || s.Closed__c == true) {
                cv.addError('Upload session expired. Reload the page and try again.');
                continue;
            }
            if (!used.containsKey(s.Id)) {
                used.put(s.Id, StashController.countUsed(s));
                accepted.put(s.Id, 0);
                bytes.put(s.Id, usedBytes(s));
            }
            if (used.get(s.Id) + accepted.get(s.Id) >= s.Max_Files__c) {
                cv.addError('File limit reached (' + Integer.valueOf(s.Max_Files__c) + ' max).');
                continue;
            }
            String ext = cv.FileExtension;
            if (String.isBlank(ext) && String.isNotBlank(cv.PathOnClient) && cv.PathOnClient.contains('.')) {
                ext = cv.PathOnClient.substringAfterLast('.');
            }
            if (String.isBlank(ext) || BLOCKED_EXTENSIONS.contains(ext.toLowerCase())) {
                cv.addError('This file type is not allowed.');
                continue;
            }
            Decimal size = cv.ContentSize == null ? 0 : cv.ContentSize;
            Decimal totalCap = (s.Max_Total_MB__c == null ? 500 : s.Max_Total_MB__c) * 1024 * 1024;
            if (bytes.get(s.Id) + size > totalCap) {
                cv.addError('This upload would exceed the total size allowed for one session.');
                continue;
            }
            if (s.Max_File_Size_MB__c != null && cv.ContentSize != null
                && cv.ContentSize > s.Max_File_Size_MB__c * 1024 * 1024) {
                cv.addError('File is larger than the ' + s.Max_File_Size_MB__c + ' MB limit.');
                continue;
            }
            List<String> allowed = StashController.parseList(s.Allowed_Extensions__c);
            if (!allowed.isEmpty() && (String.isBlank(ext) || !allowed.contains(ext.toLowerCase()))) {
                cv.addError('This file type is not allowed. Allowed: ' + String.join(allowed, ', ') + '.');
                continue;
            }

            accepted.put(s.Id, accepted.get(s.Id) + 1);
            bytes.put(s.Id, bytes.get(s.Id) + size);
            records.add(new Stash_File__c(
                Session__c = s.Id,
                Document_Id__c = cv.ContentDocumentId,
                File_Name__c = String.isBlank(ext) ? cv.Title : cv.Title + '.' + ext,
                Extension__c = ext == null ? null : ext.toLowerCase(),
                Size_Bytes__c = cv.ContentSize,
                Uploaded_By__c = UserInfo.getUserId(),
                Attached__c = false
            ));
            // Files are held on the session only. They reach the target record when the visitor
            // proceeds (finalizeSession, or the Attach action). Until then they count as not attached.
            links.add(link(cv.ContentDocumentId, s.Id));
        }
        if (!records.isEmpty()) {
            insert as system records;
        }
        if (!links.isEmpty()) {
            insert as system links;
        }
    }

    private static Set<String> tokensOf(List<ContentVersion> rows) {
        Set<String> tokens = new Set<String>();
        for (ContentVersion cv : rows) {
            if (String.isNotBlank(cv.Stash_Token_fileupload__c)) {
                tokens.add(cv.Stash_Token_fileupload__c);
            }
        }
        return tokens;
    }

    private static Map<String, Stash_Session__c> loadSessions(Set<String> tokens, Boolean lock) {
        Map<String, Stash_Session__c> out = new Map<String, Stash_Session__c>();
        List<Stash_Session__c> rows = lock
            ? [
                SELECT Id, Token__c, Max_Files__c, Max_File_Size_MB__c, Max_Total_MB__c, Allowed_Extensions__c,
                       Target_Record_Id__c, Name_Template__c, Expires_At__c, Closed__c
                FROM Stash_Session__c
                WHERE Token__c IN :tokens
                WITH SYSTEM_MODE
                FOR UPDATE
            ]
            : [
                SELECT Id, Token__c, Max_Files__c, Max_File_Size_MB__c, Max_Total_MB__c, Allowed_Extensions__c,
                       Target_Record_Id__c, Name_Template__c, Expires_At__c, Closed__c
                FROM Stash_Session__c
                WHERE Token__c IN :tokens
                WITH SYSTEM_MODE
            ];
        for (Stash_Session__c s : rows) {
            out.put(s.Token__c, s);
        }
        return out;
    }

    private static Decimal usedBytes(Stash_Session__c s) {
        List<AggregateResult> agg = [
            SELECT SUM(Size_Bytes__c) total FROM Stash_File__c WHERE Session__c = :s.Id WITH SYSTEM_MODE
        ];
        Object v = agg.isEmpty() ? null : agg[0].get('total');
        return v == null ? 0 : (Decimal) v;
    }

    private static Boolean isExpired(Stash_Session__c s) {
        return s.Expires_At__c == null || s.Expires_At__c < Datetime.now();
    }

    private static ContentDocumentLink link(Id documentId, Id entityId) {
        return new ContentDocumentLink(
            ContentDocumentId = documentId,
            LinkedEntityId = entityId,
            ShareType = 'V'
        );
    }
}

/**
 * Server side of the stashUploader LWC.
 *
 * Runs WITHOUT SHARING and in explicit system mode: guests have no access to Stash_Session__c
 * or custom metadata, so every access decision is made here instead:
 *   - limits, extensions and naming come only from Stash_Profile__mdt, never from the browser
 *   - a target record is accepted only if its object is listed in the profile's Allowed_Objects__c
 *     and it exists. No guest sharing rule is needed.
 */
public without sharing class StashController {

    private static final Integer DEFAULT_MAX_FILES = 20;
    private static final Decimal DEFAULT_MAX_SIZE_MB = 100;
    private static final Integer DEFAULT_SESSION_MINUTES = 120;
    private static final Decimal DEFAULT_MAX_TOTAL_MB = 500;
    private static final Integer DEFAULT_MAX_OPEN_SESSIONS = 100;

    @TestVisible private static Stash_Profile__mdt profileOverride;

    /**
     * Keep FALSE in production. While true, unexpected errors return the exception type, message and
     * stack trace to the browser, and the diagnose() method answers. Both are visible to anyone who can
     * call this class, guests included. Turn on only while setting up, then turn off again.
     */
    @TestVisible private static Boolean DEBUG_ERRORS = false;

    public class Check {
        @AuraEnabled public String name;
        @AuraEnabled public Boolean ok;
        @AuraEnabled public String detail;
        public Check(String name, Boolean ok, String detail) {
            this.name = name;
            this.ok = ok;
            this.detail = detail;
        }
    }

    public class FileInfo {
        @AuraEnabled public String documentId;
        @AuraEnabled public String name;
        @AuraEnabled public String extension;
        @AuraEnabled public Integer sizeBytes;
    }

    public class SessionState {
        @AuraEnabled public String token;
        @AuraEnabled public String profile;
        @AuraEnabled public Integer maxFiles;
        @AuraEnabled public Integer remaining;
        @AuraEnabled public Decimal maxFileSizeMb;
        @AuraEnabled public List<String> allowedExtensions;
        @AuraEnabled public List<FileInfo> files;
        @AuraEnabled public List<FileInfo> previousFiles;
        @AuraEnabled public Datetime expiresAt;
    }

    /**
     * @param profile          optional Stash_Profile__mdt DeveloperName. Blank = the site's API name, then "Default".
     * @param recordId         optional record the files attach to
     * @param maxFilesOverride optional page-level cap; can only LOWER the profile's limit
     * @param variables        optional "Key=Value;Key2=Value2" for {var.Key} in the file name template
     * @param extensionsOverride optional per-box file types (comma separated); can only NARROW the profile's list
     * @param boxId            optional name of this upload box. Boxes with different names never show each other's earlier files.
     * @param recordKey        secret for the target record, required when the profile sets Record_Key_Field__c
     */
    @AuraEnabled
    public static SessionState createSession(String profile, String recordId, Integer maxFilesOverride, String variables, String extensionsOverride, String boxId, String recordKey) {
        try {
            Stash_Profile__mdt p = findProfile(profile);
            requireSite(p);
            if ((variables != null && variables.length() > 2000)
                || (boxId != null && boxId.length() > 200)
                || (recordKey != null && recordKey.length() > 255)) {
                throw fail('Invalid request.');
            }
            // Cap on open sessions: bots cannot pile up unlimited sessions and fill the org.
            Integer openCap = p.Max_Open_Sessions__c != null ? Integer.valueOf(p.Max_Open_Sessions__c) : DEFAULT_MAX_OPEN_SESSIONS;
            Datetime rightNow = Datetime.now();
            Integer open = [
                SELECT COUNT() FROM Stash_Session__c
                WHERE Profile__c = :p.DeveloperName AND Expires_At__c > :rightNow AND Closed__c = false
                WITH SYSTEM_MODE
            ];
            if (open >= openCap) {
                throw fail('Uploads are busy right now. Please try again in a few minutes.');
            }

            Integer maxFiles = p.Max_Files__c != null ? Integer.valueOf(p.Max_Files__c) : DEFAULT_MAX_FILES;
            if (maxFilesOverride != null && maxFilesOverride > 0 && maxFilesOverride < maxFiles) {
                maxFiles = maxFilesOverride;
            }
            Decimal maxSize = p.Max_File_Size_MB__c != null ? p.Max_File_Size_MB__c : DEFAULT_MAX_SIZE_MB;
            Integer minutes = p.Session_Minutes__c != null ? Integer.valueOf(p.Session_Minutes__c) : DEFAULT_SESSION_MINUTES;

            Id targetId = validateTarget(recordId, p, recordKey);
            Decimal maxTotal = p.Max_Total_MB__c != null ? p.Max_Total_MB__c : DEFAULT_MAX_TOTAL_MB;

            String extensions = p.Allowed_Extensions__c;
            if (String.isNotBlank(extensionsOverride)) {
                if (extensionsOverride.length() > 500) {
                    throw fail('Invalid request.');
                }
                List<String> wanted = parseList(extensionsOverride.replace('.', ''));
                List<String> profileList = parseList(p.Allowed_Extensions__c);
                List<String> kept = new List<String>();
                for (String ext : wanted) {
                    // A box may only narrow what the profile allows, never widen it.
                    if (profileList.isEmpty() || profileList.contains(ext)) {
                        kept.add(ext);
                    }
                }
                if (kept.isEmpty()) {
                    throw fail('Invalid request.');
                }
                extensions = String.join(kept, ',');
            }

            Stash_Session__c s = new Stash_Session__c(
                Box_Key__c = boxKey(boxId, extensionsOverride, variables),
                Token__c = EncodingUtil.convertToHex(Crypto.generateAesKey(128)),
                Profile__c = p.DeveloperName,
                Target_Record_Id__c = targetId == null ? null : String.valueOf(targetId),
                Max_Files__c = maxFiles,
                Max_File_Size_MB__c = maxSize,
                Max_Total_MB__c = maxTotal,
                Closed__c = false,
                Allowed_Extensions__c = extensions,
                Name_Template__c = StashNaming.resolveSessionTemplate(
                    p.Name_Template__c, targetId, StashNaming.parseVariables(variables)
                ),
                Expires_At__c = Datetime.now().addMinutes(minutes)
            );
            insert as system s;
            return buildState(s);
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw debugFail('Uploads are unavailable right now.', e);
        }
    }

    /**
     * Which box this session belongs to. A named box uses its name. Otherwise boxes are told apart by
     * their own settings (file types and name variables). No settings at all means the default box.
     */
    @TestVisible
    private static String boxKey(String boxId, String extensionsOverride, String variables) {
        String raw = String.isNotBlank(boxId) ? 'n:' + boxId.trim().toLowerCase()
            : (String.isBlank(extensionsOverride) && String.isBlank(variables)) ? null
            : 's:' + (extensionsOverride == null ? '' : extensionsOverride.toLowerCase().replace(' ', '')) + '|' + (variables == null ? '' : variables);
        if (raw == null) {
            return null;
        }
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(raw))).substring(0, 32);
    }

    /**
     * Called when the visitor proceeds (Next, Finish or Submit). Until then uploaded files are only
     * held on the session. This links them to the session's target record. Safe to call more than once.
     * closeAfter = true also closes the session, so its token stops working for good.
     */
    @AuraEnabled
    public static Integer finalizeSession(String token, Boolean closeAfter) {
        try {
            Stash_Session__c s = loadSession(token);
            if (s == null || s.Expires_At__c < Datetime.now()) {
                throw fail('Your upload session has expired. Please upload again.');
            }
            if (String.isBlank(s.Target_Record_Id__c)) {
                return 0; // nothing to attach to here; the Attach action handles this case
            }
            return StashAttachAction.attachOne(token, Id.valueOf(s.Target_Record_Id__c), closeAfter == true).filesAttached;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw debugFail('Could not finish the upload.', e);
        }
    }

    /** Current files and remaining quota for a session. */
    @AuraEnabled
    public static SessionState getState(String token) {
        try {
            return doGetState(token);
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw debugFail('Could not load the upload session.', e);
        }
    }

    private static SessionState doGetState(String token) {
        Stash_Session__c s = loadSession(token);
        if (s == null) {
            throw fail('Upload session not found. Reload the page.');
        }
        return buildState(s);
    }

    /** Lets the visitor remove a file uploaded in this session (frees a slot). */
    @AuraEnabled
    public static void removeFile(String token, String documentId) {
        try {
            doRemoveFile(token, documentId);
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw debugFail('Could not remove the file.', e);
        }
    }

    private static void doRemoveFile(String token, String documentId) {
        if (String.isBlank(token) || String.isBlank(documentId)) {
            throw fail('Invalid request.');
        }
        Stash_Session__c s = loadSession(token);
        if (s == null || s.Expires_At__c < Datetime.now() || s.Closed__c == true) {
            throw fail('Upload session expired. Reload the page.');
        }
        // Only a file recorded against this session, and not yet submitted, can be removed. Once a
        // file has reached a record, a session token can never delete it.
        List<Stash_File__c> match = [
            SELECT Id FROM Stash_File__c
            WHERE Session__c = :s.Id AND Document_Id__c = :documentId AND Attached__c = false
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (match.isEmpty()) {
            throw fail('This file can no longer be removed.');
        }
        delete as system match;
        delete as system new ContentDocument(Id = Id.valueOf(documentId));
    }

    /**
     * Debug aid: runs the same checks an upload depends on, as the CURRENT user (so as the guest
     * when called from the site), and reports each as ok / not ok with detail.
     */
    @AuraEnabled
    public static List<Check> diagnose(String token, String profile, String recordId) {
        if (!DEBUG_ERRORS) {
            throw fail('Diagnostics are turned off.');
        }
        List<Check> out = new List<Check>();
        String site = Site.getName();
        out.add(new Check('Running as', true, UserInfo.getUserType() + ' user, site: ' + (site == null ? '(none)' : site)));

        Stash_Profile__mdt p;
        try {
            p = findProfile(profile);
            out.add(new Check('Profile', true, p.DeveloperName + ': max ' + p.Max_Files__c + ' files, '
                + p.Max_File_Size_MB__c + ' MB, objects=' + p.Allowed_Objects__c + ', template=' + p.Name_Template__c));
        } catch (Exception e) {
            out.add(new Check('Profile', false, e.getMessage()));
        }

        if (String.isBlank(recordId)) {
            out.add(new Check('Target record', true, 'None passed. Files stay on the session until the Attach action links them.'));
        } else if (p != null) {
            try {
                Id target = validateTarget(recordId, p);
                out.add(new Check('Target record', true, String.valueOf(target) + ' (' + target.getSObjectType().getDescribe().getName() + ') is allowed and exists'));
            } catch (Exception e) {
                out.add(new Check('Target record', false, e.getMessage() + ' (record ' + recordId + ')'));
            }
        }

        try {
            Schema.DescribeFieldResult f = ContentVersion.Stash_Token_fileupload__c.getDescribe();
            out.add(new Check('Field access: Stash Token (read)', f.isAccessible(), f.isAccessible() ? 'ok' : 'Give this user Read on Content Version > Stash Token'));
            out.add(new Check('Field access: Stash Token (edit)', f.isUpdateable(), f.isUpdateable() ? 'ok' : 'Give this user Edit on Content Version > Stash Token. Uploads fail without it.'));
        } catch (Exception e) {
            out.add(new Check('Field access: Stash Token', false, e.getMessage()));
        }

        try {
            if (String.isBlank(token)) {
                out.add(new Check('Session', false, 'No session token yet. Session creation failed, see the error above.'));
            } else {
                Stash_Session__c s = loadSession(token);
                if (s == null) {
                    out.add(new Check('Session', false, 'Token not found in the org.'));
                } else {
                    Long minutes = (s.Expires_At__c.getTime() - Datetime.now().getTime()) / 60000;
                    out.add(new Check('Session', minutes > 0, 'expires in ' + minutes + ' min, '
                        + Math.max(0, Integer.valueOf(s.Max_Files__c) - countUsed(s)) + ' of ' + Integer.valueOf(s.Max_Files__c) + ' files left'));
                }
            }
        } catch (Exception e) {
            out.add(new Check('Session', false, e.getMessage()));
        }

        try {
            if (!String.isBlank(token)) {
                Stash_Session__c cur = loadSession(token);
                if (cur != null) {
                    Integer viaCount = countUsed(cur);
                    Integer viaList = buildState(cur).files.size();
                    out.add(new Check('Files found for this session', viaCount > 0 && viaList > 0,
                        'count query=' + viaCount + ', list query=' + viaList));
                }
            }
        } catch (Exception e) {
            out.add(new Check('Files found for this session', false, e.getMessage()));
        }

        try {
            Map<String, System.OrgLimit> limits = System.OrgLimits.getMap();
            for (String key : new List<String>{ 'DataStorageMB', 'FileStorageMB' }) {
                if (limits.containsKey(key)) {
                    System.OrgLimit l = limits.get(key);
                    out.add(new Check('Org limit: ' + key, l.getValue() < l.getLimit(), 'value ' + l.getValue() + ', limit ' + l.getLimit()));
                }
            }
        } catch (Exception e) {
            out.add(new Check('Org limits', false, e.getMessage()));
        }
        return out;
    }

    // ------------------------------------------------------------- shared helpers

    public static Stash_Session__c loadSession(String token) {
        if (String.isBlank(token)) {
            return null;
        }
        List<Stash_Session__c> rows = [
            SELECT Id, Token__c, Profile__c, Max_Files__c, Max_File_Size_MB__c, Allowed_Extensions__c,
                   Target_Record_Id__c, Name_Template__c, Expires_At__c, Box_Key__c, Closed__c, Max_Total_MB__c
            FROM Stash_Session__c
            WHERE Token__c = :token
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    /** Files uploaded in THIS session, from Stash's own file records (guests cannot read Salesforce Files). */
    public static Integer countUsed(Stash_Session__c s) {
        return [SELECT COUNT() FROM Stash_File__c WHERE Session__c = :s.Id WITH SYSTEM_MODE];
    }

    public static List<String> parseList(String csv) {
        List<String> out = new List<String>();
        if (String.isBlank(csv)) {
            return out;
        }
        for (String part : csv.split(',')) {
            String item = part.trim();
            if (item.startsWith('.')) {
                item = item.substring(1);
            }
            if (String.isNotBlank(item)) {
                out.add(item.toLowerCase());
            }
        }
        return out;
    }

    public static Stash_Profile__mdt loadProfile(String developerName) {
        if (profileOverride != null) {
            return profileOverride;
        }
        List<Stash_Profile__mdt> rows = [
            SELECT DeveloperName, Max_Files__c, Max_File_Size_MB__c, Allowed_Extensions__c,
                   Allowed_Objects__c, Allowed_Sites__c, Show_Previous_Files__c, Name_Template__c, Session_Minutes__c,
                   Max_Total_MB__c, Max_Open_Sessions__c, Record_Key_Field__c, Max_Files_Per_Record__c
            FROM Stash_Profile__mdt
            WHERE DeveloperName = :developerName
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    /**
     * Files uploaded to the same record in earlier sessions. Display only: they never count toward this
     * session's limit. Off unless the profile turns it on, because anyone who can open the page for a
     * record would see those file names.
     */
    private static List<FileInfo> previousFilesFor(Stash_Session__c s) {
        List<FileInfo> out = new List<FileInfo>();
        if (String.isBlank(s.Target_Record_Id__c)) {
            return out;
        }
        Stash_Profile__mdt p = loadProfile(s.Profile__c);
        if (p == null || p.Show_Previous_Files__c != true) {
            return out;
        }
        Id target = Id.valueOf(s.Target_Record_Id__c);
        // Only files that are still on the record (staff may have deleted some since).
        Set<Id> stillThere = new Set<Id>();
        for (ContentDocumentLink l : [
            SELECT ContentDocumentId FROM ContentDocumentLink WHERE LinkedEntityId = :target WITH SYSTEM_MODE
        ]) {
            stillThere.add(l.ContentDocumentId);
        }
        Set<String> seen = new Set<String>();
        // Files from sessions that are still stored.
        for (Stash_File__c sf : [
            SELECT Document_Id__c, File_Name__c, Extension__c, Size_Bytes__c
            FROM Stash_File__c
            WHERE Session__c != :s.Id AND Session__r.Target_Record_Id__c = :s.Target_Record_Id__c
              AND Session__r.Box_Key__c = :s.Box_Key__c
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC, Id
            LIMIT 200
        ]) {
            if (!stillThere.contains((Id) sf.Document_Id__c) || !seen.add(sf.Document_Id__c)) {
                continue;
            }
            out.add(earlierFile(String.valueOf(sf.Id), sf.File_Name__c, sf.Extension__c, sf.Size_Bytes__c));
        }
        // Files from sessions the nightly cleanup has already removed. The durable history keeps them.
        for (Stash_Upload_History__c h : [
            SELECT Id, Document_Id__c, File_Name__c, Extension__c, Size_Bytes__c
            FROM Stash_Upload_History__c
            WHERE Target_Record_Id__c = :s.Target_Record_Id__c AND Box_Key__c = :s.Box_Key__c
            WITH SYSTEM_MODE
            ORDER BY Uploaded_At__c DESC, Id
            LIMIT 200
        ]) {
            if (!stillThere.contains((Id) h.Document_Id__c) || !seen.add(h.Document_Id__c)) {
                continue;
            }
            out.add(earlierFile(String.valueOf(h.Id), h.File_Name__c, h.Extension__c, h.Size_Bytes__c));
        }
        return out;
    }

    /** Earlier files are shown by name only. The id is Stash's own row id, never the file's id. */
    private static FileInfo earlierFile(String rowId, String name, String extension, Decimal sizeBytes) {
        FileInfo f = new FileInfo();
        f.documentId = rowId;
        f.extension = extension == null ? '' : extension.toLowerCase();
        f.name = name;
        f.sizeBytes = sizeBytes == null ? null : sizeBytes.intValue();
        return f;
    }

    private static SessionState buildState(Stash_Session__c s) {
        SessionState st = new SessionState();
        st.token = s.Token__c;
        st.profile = s.Profile__c;
        st.expiresAt = s.Expires_At__c;
        st.maxFiles = Integer.valueOf(s.Max_Files__c);
        st.remaining = Math.max(0, st.maxFiles - countUsed(s));
        st.maxFileSizeMb = s.Max_File_Size_MB__c;
        st.allowedExtensions = parseList(s.Allowed_Extensions__c);
        st.files = new List<FileInfo>();
        for (Stash_File__c sf : [
            SELECT Document_Id__c, File_Name__c, Extension__c, Size_Bytes__c
            FROM Stash_File__c
            WHERE Session__c = :s.Id
            WITH SYSTEM_MODE
            ORDER BY CreatedDate, Id
            LIMIT 500
        ]) {
            FileInfo f = new FileInfo();
            f.documentId = sf.Document_Id__c;
            f.extension = sf.Extension__c == null ? '' : sf.Extension__c.toLowerCase();
            f.name = sf.File_Name__c;
            f.sizeBytes = sf.Size_Bytes__c == null ? null : sf.Size_Bytes__c.intValue();
            st.files.add(f);
        }
        st.previousFiles = previousFilesFor(s);
        return st;
    }

    /**
     * The browser chooses which profile to ask for, so a profile can limit where it may be used.
     * Allowed_Sites__c is a comma list of site API names. Blank means any site.
     * Signed-in users in Lightning (no site) are not affected.
     */
    private static void requireSite(Stash_Profile__mdt p) {
        List<String> sites = parseList(p.Allowed_Sites__c);
        String current = Site.getName();
        if (!sites.isEmpty() && current != null && !sites.contains(current.toLowerCase())) {
            throw fail('Uploads are not configured for this site.');
        }
    }

    private static Stash_Profile__mdt findProfile(String requested) {
        if (profileOverride != null) {
            return profileOverride;
        }
        List<String> names = new List<String>();
        if (String.isNotBlank(requested)) {
            names.add(requested.trim());
        } else {
            String siteName = Site.getName();
            if (String.isNotBlank(siteName)) {
                names.add(siteName);
            }
            names.add('Default');
        }
        for (String n : names) {
            Stash_Profile__mdt p = loadProfile(n);
            if (p != null) {
                return p;
            }
        }
        throw fail('Uploads are not configured for this site.');
    }

    /** Object and existence checks, then the record key when the profile requires one. */
    private static Id validateTarget(String recordId, Stash_Profile__mdt p, String recordKey) {
        Id targetId = validateTarget(recordId, p);
        if (targetId != null && String.isNotBlank(p.Record_Key_Field__c)) {
            String field = p.Record_Key_Field__c.trim().toLowerCase();
            Schema.DescribeSObjectResult describe = targetId.getSObjectType().getDescribe();
            Schema.SObjectField f = describe.fields.getMap().get(field);
            if (f == null || f.getDescribe().getType() != Schema.DisplayType.STRING || String.isBlank(recordKey)) {
                throw fail('This record cannot accept uploads.');
            }
            List<SObject> rows = Database.queryWithBinds(
                'SELECT ' + field + ' FROM ' + describe.getName() + ' WHERE Id = :rid LIMIT 1',
                new Map<String, Object>{ 'rid' => targetId },
                AccessLevel.SYSTEM_MODE
            );
            String actual = rows.isEmpty() ? null : (String) rows[0].get(field);
            // A blank key on the record never matches, so a missing key cannot open the door.
            if (String.isBlank(actual) || !actual.equals(recordKey)) {
                throw fail('This record cannot accept uploads.');
            }
        }
        return targetId;
    }

    private static Id validateTarget(String recordId, Stash_Profile__mdt p) {
        if (String.isBlank(recordId)) {
            return null;
        }
        Id targetId;
        try {
            targetId = Id.valueOf(recordId);
        } catch (Exception e) {
            throw fail('This record cannot accept uploads.');
        }
        Schema.DescribeSObjectResult describe = targetId.getSObjectType().getDescribe();
        if (!parseList(p.Allowed_Objects__c).contains(describe.getName().toLowerCase())) {
            throw fail('This record cannot accept uploads.');
        }
        List<SObject> exists = Database.queryWithBinds(
            'SELECT Id FROM ' + describe.getName() + ' WHERE Id = :rid LIMIT 1',
            new Map<String, Object>{ 'rid' => targetId },
            AccessLevel.SYSTEM_MODE
        );
        if (exists.isEmpty()) {
            throw fail('This record cannot accept uploads.');
        }
        return targetId;
    }

    private static AuraHandledException debugFail(String friendly, Exception e) {
        if (!DEBUG_ERRORS) {
            return fail(friendly);
        }
        String stack = String.isBlank(e.getStackTraceString()) ? '' : ' | ' + e.getStackTraceString().replace('\n', ' > ');
        String detail = friendly + ' [' + e.getTypeName() + ': ' + e.getMessage() + ' | line ' + e.getLineNumber() + stack + ']';
        return fail(detail.length() > 900 ? detail.substring(0, 900) : detail);
    }

    private static AuraHandledException fail(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}

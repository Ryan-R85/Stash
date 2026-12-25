/**
 * All the work behind Stash: sessions, limits, profiles, naming, the ContentVersion trigger and diagnostics.
 *
 * Runs WITHOUT SHARING and in explicit system mode, because guests have no access to Stash's objects, its
 * settings or the target records. Every access decision is made here in code instead. Nothing in this class
 * can be called from a page by a guest: they are given StashController and StashAttachAction only.
 */
public without sharing class StashService {

    // -------------------------------------------------------------- sessions

    private static final Decimal DEFAULT_MAX_SIZE_MB = 100;
    private static final Integer DEFAULT_SESSION_MINUTES = 120;
    private static final Decimal DEFAULT_MAX_TOTAL_MB = 500;

    /**
     * Starts a session for a request, after every limit and target check.
     * @param r The request from the page or flow.
     * @return The new session's state.
     */
    public static StashController.SessionState createSession(StashController.SessionRequest r) {
        Stash_Profile__mdt p = findProfile(r.profile);
        requireSite(p);
        checkRequestSize(r);
        checkOpenSessions(p);

        Stash_Session__c s = new Stash_Session__c(
            Token__c = EncodingUtil.convertToHex(Crypto.generateAesKey(128)),
            Profile__c = p.DeveloperName,
            Max_Files__c = maxFilesFor(p, r.maxFilesOverride),
            Max_File_Size_MB__c = p.Max_File_Size_MB__c != null ? p.Max_File_Size_MB__c : DEFAULT_MAX_SIZE_MB,
            Max_Total_MB__c = p.Max_Total_MB__c != null ? p.Max_Total_MB__c : DEFAULT_MAX_TOTAL_MB,
            Closed__c = false,
            Expires_At__c = Datetime.now().addMinutes(p.Session_Minutes__c != null ? Integer.valueOf(p.Session_Minutes__c) : DEFAULT_SESSION_MINUTES)
        );
        Id targetId = validateTarget(r.recordId, p, r.recordKey);
        s.Target_Record_Id__c = targetId == null ? null : String.valueOf(targetId);
        s.Allowed_Extensions__c = narrowedExtensions(p, r.extensionsOverride);
        s.Box_Key__c = boxKey(r.boxId, r.extensionsOverride, r.variables);
        s.Name_Template__c = resolveSessionTemplate(
            p.Name_Template__c, targetId, parseVariables(r.variables)
        );
        insert as system s;
        return buildState(s);
    }

    /**
     * Which box this session belongs to. A named box uses its name. Otherwise boxes are told apart by
     * their own settings (file types and name variables). No settings at all means the default box.
     * @param boxId The box name, may be blank.
     * @param extensionsOverride The box's file types, may be blank.
     * @param variables The box's name variables, may be blank.
     * @return A short key, or null for the default box.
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
     * Finds a session by its token.
     * @param token The session token.
     * @return The session, or null.
     */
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

    /**
     * Files uploaded in THIS session, from Stash's own file records (guests cannot read Salesforce Files).
     * @param s The session.
     * @return How many files it holds.
     */
    public static Integer countUsed(Stash_Session__c s) {
        return [SELECT COUNT() FROM Stash_File__c WHERE Session__c = :s.Id WITH SYSTEM_MODE];
    }

    // ------------------------------------------ limits when a session starts

    private static final Integer DEFAULT_MAX_FILES = 20;
    private static final Integer DEFAULT_MAX_OPEN_SESSIONS = 100;
    private static final String INVALID = 'Invalid request.';

    /**
     * Refuses oversized values from the browser.
     * @param r The request.
     */
    public static void checkRequestSize(StashController.SessionRequest r) {
        if ((r.variables != null && r.variables.length() > 2000)
            || (r.boxId != null && r.boxId.length() > 200)
            || (r.recordKey != null && r.recordKey.length() > 255)) {
            throw fail(INVALID);
        }
    }

    /**
     * Cap on open sessions: bots cannot pile up unlimited sessions and fill the org.
     * @param p The profile.
     */
    public static void checkOpenSessions(Stash_Profile__mdt p) {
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
    }

    /**
     * The file cap for a session. A page-level cap can only LOWER the profile's limit.
     * @param p The profile.
     * @param maxFilesOverride The page's cap, may be null.
     * @return The cap to use.
     */
    public static Integer maxFilesFor(Stash_Profile__mdt p, Integer maxFilesOverride) {
        Integer maxFiles = p.Max_Files__c != null ? Integer.valueOf(p.Max_Files__c) : DEFAULT_MAX_FILES;
        if (maxFilesOverride != null && maxFilesOverride > 0 && maxFilesOverride < maxFiles) {
            return maxFilesOverride;
        }
        return maxFiles;
    }

    /**
     * The file types for a session. A box may only narrow what the profile allows, never widen it.
     * @param p The profile.
     * @param extensionsOverride The box's types, may be blank.
     * @return The types to allow.
     */
    public static String narrowedExtensions(Stash_Profile__mdt p, String extensionsOverride) {
        if (String.isBlank(extensionsOverride)) {
            return p.Allowed_Extensions__c;
        }
        if (extensionsOverride.length() > 500) {
            throw fail(INVALID);
        }
        List<String> profileList = parseList(p.Allowed_Extensions__c);
        List<String> kept = new List<String>();
        for (String ext : parseList(extensionsOverride.replace('.', ''))) {
            if (profileList.isEmpty() || profileList.contains(ext)) {
                kept.add(ext);
            }
        }
        if (kept.isEmpty()) {
            throw fail(INVALID);
        }
        return String.join(kept, ',');
    }

    // ------------------------------------------- profiles and target records

    private static final String CANNOT_ACCEPT = 'This record cannot accept uploads.';

    @TestVisible private static Stash_Profile__mdt profileOverride;
    @TestVisible private static String siteOverride;

    /**
     * Loads one profile by its DeveloperName.
     * @param developerName The profile name.
     * @return The profile, or null when there is none.
     */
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
     * Picks the profile for a request: the one asked for, else the site's own, else Default.
     * @param requested The requested profile name, may be blank.
     * @return The profile.
     */
    public static Stash_Profile__mdt findProfile(String requested) {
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

    /**
     * The browser chooses which profile to ask for, so a profile can limit where it may be used.
     * Allowed_Sites__c is a comma list of site API names. Blank means any site.
     * Signed-in users in Lightning (no site) are not affected.
     * @param p The profile.
     */
    public static void requireSite(Stash_Profile__mdt p) {
        List<String> sites = parseList(p.Allowed_Sites__c);
        String current = siteOverride == null ? Site.getName() : siteOverride;
        if (!sites.isEmpty() && current != null && !sites.contains(current.toLowerCase())) {
            throw fail('Uploads are not configured for this site.');
        }
    }

    /**
     * Object and existence checks, then the record key when the profile requires one.
     * @param recordId The record id as text, may be blank.
     * @param p The profile.
     * @param recordKey The secret the visitor supplied for the record.
     * @return The record id, or null when none was given.
     */
    public static Id validateTarget(String recordId, Stash_Profile__mdt p, String recordKey) {
        Id targetId = validateTarget(recordId, p);
        if (targetId != null && String.isNotBlank(p.Record_Key_Field__c)) {
            checkRecordKey(targetId, p.Record_Key_Field__c.trim().toLowerCase(), recordKey);
        }
        return targetId;
    }

    private static void checkRecordKey(Id targetId, String field, String recordKey) {
        Schema.DescribeSObjectResult describe = targetId.getSObjectType().getDescribe();
        Schema.SObjectField f = describe.fields.getMap().get(field);
        if (f == null || f.getDescribe().getType() != Schema.DisplayType.STRING || String.isBlank(recordKey)) {
            throw fail(CANNOT_ACCEPT);
        }
        List<SObject> rows = Database.queryWithBinds(
            'SELECT ' + field + ' FROM ' + describe.getName() + ' WHERE Id = :rid LIMIT 1',
            new Map<String, Object>{ 'rid' => targetId },
            AccessLevel.SYSTEM_MODE
        );
        String actual = rows.isEmpty() ? null : (String) rows[0].get(field);
        // A blank key on the record never matches, so a missing key cannot open the door.
        if (String.isBlank(actual) || !actual.equals(recordKey)) {
            throw fail(CANNOT_ACCEPT);
        }
    }

    /**
     * Object and existence checks.
     * @param recordId The record id as text, may be blank.
     * @param p The profile.
     * @return The record id, or null when none was given.
     */
    public static Id validateTarget(String recordId, Stash_Profile__mdt p) {
        if (String.isBlank(recordId)) {
            return null;
        }
        Id targetId = toId(recordId);
        Schema.DescribeSObjectResult describe = targetId.getSObjectType().getDescribe();
        if (!parseList(p.Allowed_Objects__c).contains(describe.getName().toLowerCase())) {
            throw fail(CANNOT_ACCEPT);
        }
        List<SObject> exists = Database.queryWithBinds(
            'SELECT Id FROM ' + describe.getName() + ' WHERE Id = :rid LIMIT 1',
            new Map<String, Object>{ 'rid' => targetId },
            AccessLevel.SYSTEM_MODE
        );
        if (exists.isEmpty()) {
            throw fail(CANNOT_ACCEPT);
        }
        return targetId;
    }

    private static Id toId(String recordId) {
        try {
            return Id.valueOf(recordId);
        } catch (Exception e) {
            throw fail(CANNOT_ACCEPT);
        }
    }

    // --------------------------------------------------- what the page shows

    /** What the earlier-files lookup has collected so far. */
    private class Earlier {
        Set<Id> stillThere = new Set<Id>();
        Set<String> seen = new Set<String>();
        List<StashController.FileInfo> out = new List<StashController.FileInfo>();
    }

    /**
     * Current files and remaining quota for a session.
     * @param s The session.
     * @return The state for the page.
     */
    public static StashController.SessionState buildState(Stash_Session__c s) {
        StashController.SessionState st = new StashController.SessionState();
        st.token = s.Token__c;
        st.profile = s.Profile__c;
        st.expiresAt = s.Expires_At__c;
        st.maxFiles = Integer.valueOf(s.Max_Files__c);
        st.remaining = Math.max(0, st.maxFiles - countUsed(s));
        st.maxFileSizeMb = s.Max_File_Size_MB__c;
        st.allowedExtensions = parseList(s.Allowed_Extensions__c);
        st.files = new List<StashController.FileInfo>();
        for (Stash_File__c sf : [
            SELECT Document_Id__c, File_Name__c, Extension__c, Size_Bytes__c
            FROM Stash_File__c
            WHERE Session__c = :s.Id
            WITH SYSTEM_MODE
            ORDER BY CreatedDate, Id
            LIMIT 500
        ]) {
            st.files.add(fileInfo(sf.Document_Id__c, sf));
        }
        st.previousFiles = previousFilesFor(s);
        return st;
    }

    // Earlier files are shown by name only. The id is Stash's own row id, never the file's id.
    private static StashController.FileInfo fileInfo(String documentId, SObject row) {
        String extension = (String) row.get('Extension__c');
        Decimal sizeBytes = (Decimal) row.get('Size_Bytes__c');
        StashController.FileInfo f = new StashController.FileInfo();
        f.documentId = documentId;
        f.extension = extension == null ? '' : extension.toLowerCase();
        f.name = (String) row.get('File_Name__c');
        f.sizeBytes = sizeBytes == null ? null : sizeBytes.intValue();
        return f;
    }

    // Files uploaded to the same record in earlier sessions. Display only: they never count toward this
    // session's limit. Off unless the profile turns it on, because anyone who can open the page for a
    // record would see those file names.
    private static List<StashController.FileInfo> previousFilesFor(Stash_Session__c s) {
        Earlier e = new Earlier();
        if (String.isBlank(s.Target_Record_Id__c)) {
            return e.out;
        }
        Stash_Profile__mdt p = loadProfile(s.Profile__c);
        if (p == null || p.Show_Previous_Files__c != true) {
            return e.out;
        }
        // Only files that are still on the record (staff may have deleted some since).
        for (ContentDocumentLink l : [
            SELECT ContentDocumentId FROM ContentDocumentLink
            WHERE LinkedEntityId = :Id.valueOf(s.Target_Record_Id__c) WITH SYSTEM_MODE
        ]) {
            e.stillThere.add(l.ContentDocumentId);
        }
        fromSessions(s, e);
        fromHistory(s, e);
        return e.out;
    }

    // Files from sessions that are still stored.
    private static void fromSessions(Stash_Session__c s, Earlier e) {
        for (Stash_File__c sf : [
            SELECT Document_Id__c, File_Name__c, Extension__c, Size_Bytes__c
            FROM Stash_File__c
            WHERE Session__c != :s.Id AND Session__r.Target_Record_Id__c = :s.Target_Record_Id__c
              AND Session__r.Box_Key__c = :s.Box_Key__c
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC, Id
            LIMIT 200
        ]) {
            if (isNew(e, sf.Document_Id__c)) {
                e.out.add(fileInfo(String.valueOf(sf.Id), sf));
            }
        }
    }

    // Files from sessions the nightly cleanup has already removed. The durable history keeps them.
    private static void fromHistory(Stash_Session__c s, Earlier e) {
        for (Stash_Upload_History__c h : [
            SELECT Id, Document_Id__c, File_Name__c, Extension__c, Size_Bytes__c
            FROM Stash_Upload_History__c
            WHERE Target_Record_Id__c = :s.Target_Record_Id__c AND Box_Key__c = :s.Box_Key__c
            WITH SYSTEM_MODE
            ORDER BY Uploaded_At__c DESC, Id
            LIMIT 200
        ]) {
            if (isNew(e, h.Document_Id__c)) {
                e.out.add(fileInfo(String.valueOf(h.Id), h));
            }
        }
    }

    // True when the file is still on the record and has not been listed yet.
    private static Boolean isNew(Earlier e, String documentId) {
        return e.stillThere.contains((Id) documentId) && e.seen.add(documentId);
    }

    // ------------------------------------------------------- removing a file

    /**
     * Removes a file uploaded in this session (frees a slot). Only a file recorded against the session,
     * and not yet submitted, can be removed. Once a file has reached a record, a session token can never
     * delete it.
     * @param token The session token.
     * @param documentId The file to remove.
     */
    public static void removeFile(String token, String documentId) {
        if (String.isBlank(token) || String.isBlank(documentId)) {
            throw fail('Invalid request.');
        }
        Stash_Session__c s = openSession(token);
        List<Stash_File__c> match = [
            SELECT Id, Extension__c, Size_Bytes__c, CreatedDate, Uploaded_By__c FROM Stash_File__c
            WHERE Session__c = :s.Id AND Document_Id__c = :documentId AND Attached__c = false
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (match.isEmpty()) {
            throw fail('This file can no longer be removed.');
        }
        delete as system match;
        delete as system new ContentDocument(Id = Id.valueOf(documentId));
        // Keep a trace of the removal, without the file name. It is settled, so the nightly job skips it.
        insert as system new Stash_Abandoned_Upload__c(
            Document_Id__c = documentId, Extension__c = match[0].Extension__c, Size_Bytes__c = match[0].Size_Bytes__c,
            Uploaded_At__c = match[0].CreatedDate, Uploaded_By__c = match[0].Uploaded_By__c,
            Profile__c = s.Profile__c, Target_Record_Id__c = s.Target_Record_Id__c,
            Retention_Result__c = 'Removed by uploader', Retention_At__c = Datetime.now(),
            Details__c = 'Removed by the uploader before it was submitted.'
        );
    }

    private static Stash_Session__c openSession(String token) {
        Stash_Session__c s = loadSession(token);
        if (s == null || s.Expires_At__c < Datetime.now() || s.Closed__c == true) {
            throw fail('Upload session expired. Reload the page.');
        }
        return s;
    }

    // ------------------------------------------------------------ file names

    private static final Pattern RECORD_TOKEN = Pattern.compile('\\{record\\.([A-Za-z0-9_]+)\\}');
    private static final Pattern VAR_TOKEN = Pattern.compile('(?i)\\{var\\.([A-Za-z0-9_]+)\\}');
    private static final Integer MAX_NAME_LENGTH = 100;

    /**
     * "Project=Acme;Region=West" -> {project: Acme, region: West} (keys lower-cased).
     * @param raw The variables text.
     * @return The variables by lower case key.
     */
    public static Map<String, String> parseVariables(String raw) {
        Map<String, String> out = new Map<String, String>();
        if (String.isBlank(raw)) {
            return out;
        }
        // The browser can send anything here, so bound the work.
        String bounded = raw.length() > 2000 ? raw.substring(0, 2000) : raw;
        for (String pair : bounded.split(';')) {
            Integer eq = pair.indexOf('=');
            if (eq > 0) {
                out.put(pair.substring(0, eq).trim().toLowerCase(), sanitize(pair.substring(eq + 1)));
            }
        }
        return out;
    }

    /**
     * Removes characters that are unsafe in file names and caps the length.
     * @param value The text to clean.
     * @return The cleaned text.
     */
    public static String sanitize(String value) {
        if (String.isBlank(value)) {
            return '';
        }
        String cleaned = value.replaceAll('[\\\\/:*?"<>|{}\\r\\n\\t]', ' ').replaceAll('\\s+', ' ').trim();
        if (cleaned.length() > MAX_NAME_LENGTH) {
            cleaned = cleaned.substring(0, MAX_NAME_LENGTH).trim();
        }
        return cleaned;
    }

    /**
     * Stage 1. Returns null when there is no template.
     * @param template The profile's name template.
     * @param recordId The target record, may be null.
     * @param vars The {var.Key} values.
     * @return The template with record fields and variables filled in.
     */
    public static String resolveSessionTemplate(String template, Id recordId, Map<String, String> vars) {
        if (String.isBlank(template)) {
            return null;
        }
        String out = replaceTokens(template, VAR_TOKEN, vars);
        out = replaceTokens(out, RECORD_TOKEN, recordValues(out, recordId));
        return out.length() > 255 ? out.substring(0, 255) : out;
    }

    private static Map<String, String> recordValues(String template, Id recordId) {
        Map<String, String> recordValues = new Map<String, String>();
        if (recordId == null) {
            return recordValues;
        }
        Schema.DescribeSObjectResult describe = recordId.getSObjectType().getDescribe();
        Set<String> wanted = wantedFields(template, describe.fields.getMap());
        if (wanted.isEmpty()) {
            return recordValues;
        }
        String soql = 'SELECT ' + String.join(new List<String>(wanted), ',')
            + ' FROM ' + describe.getName() + ' WHERE Id = :rid LIMIT 1';
        List<SObject> rows = Database.queryWithBinds(
            soql, new Map<String, Object>{ 'rid' => recordId }, AccessLevel.SYSTEM_MODE
        );
        for (SObject row : rows) {
            for (String field : wanted) {
                Object value = row.get(field);
                recordValues.put(field, value == null ? '' : sanitize(String.valueOf(value)));
            }
        }
        return recordValues;
    }

    private static Set<String> wantedFields(String template, Map<String, Schema.SObjectField> fieldMap) {
        Set<String> wanted = new Set<String>();
        Matcher m = RECORD_TOKEN.matcher(template);
        while (m.find()) {
            String field = m.group(1).toLowerCase();
            if (fieldMap.containsKey(field)) {
                wanted.add(field);
            }
        }
        return wanted;
    }

    /**
     * Stage 2. Returns the new Title (no extension).
     * @param template The session's name template.
     * @param original The visitor's file name.
     * @param index Position of the file in the session.
     * @return The cleaned title.
     */
    public static String fileTitle(String template, String original, Integer index) {
        if (String.isBlank(template)) {
            return original;
        }
        Datetime now = Datetime.now();
        Boolean unique = template.contains('{original}') || template.contains('{index}');
        String title = template
            .replace('{original}', original == null ? '' : original)
            .replace('{index}', String.valueOf(index))
            .replace('{datetime}', now.format('yyyyMMdd-HHmmss'))
            .replace('{date}', now.format('yyyy-MM-dd'))
            .replace('{time}', now.format('HHmmss'));
        title = sanitize(title);
        // A blank record name leaves stray separators at the ends. Trim them.
        title = title.replaceAll('^[\\s_\\-.]+|[\\s_\\-.]+$', '');
        if (String.isBlank(title)) {
            return original;
        }
        // A template with no per-file token would give every file the same name.
        return unique ? title : sanitize(title + '-' + index);
    }

    /**
     * Replaces each token with its value, or nothing when the value is missing.
     * @param input The text.
     * @param p The token pattern.
     * @param values The values by lower case key.
     * @return The filled text.
     */
    private static String replaceTokens(String input, Pattern p, Map<String, String> values) {
        Matcher m = p.matcher(input);
        String result = '';
        Integer last = 0;
        while (m.find()) {
            result += input.substring(last, m.start());
            String key = m.group(1).toLowerCase();
            result += values.containsKey(key) ? values.get(key) : '';
            last = m.end();
        }
        return result + input.substring(last);
    }

    // ---------------------------------------------- sessions for the trigger

    /**
     * Tokens carried by a batch of new files.
     * @param rows The new files.
     * @return The distinct tokens.
     */
    public static Set<String> tokensOf(List<ContentVersion> rows) {
        Set<String> tokens = new Set<String>();
        for (ContentVersion cv : rows) {
            if (String.isNotBlank(cv.Stash_Token_fileupload__c)) {
                tokens.add(cv.Stash_Token_fileupload__c);
            }
        }
        return tokens;
    }

    /**
     * Loads the sessions for some tokens.
     * @param tokens The tokens.
     * @return The sessions by token.
     */
    public static Map<String, Stash_Session__c> loadSessions(Set<String> tokens) {
        return byToken([
            SELECT Id, Token__c, Max_Files__c, Max_File_Size_MB__c, Max_Total_MB__c, Allowed_Extensions__c,
                   Target_Record_Id__c, Name_Template__c, Expires_At__c, Closed__c
            FROM Stash_Session__c
            WHERE Token__c IN :tokens
            WITH SYSTEM_MODE
        ]);
    }

    /**
     * Loads the sessions for some tokens and locks them until the transaction ends, so parallel uploads
     * cannot slip past the limits together.
     * @param tokens The tokens.
     * @return The sessions by token.
     */
    public static Map<String, Stash_Session__c> lockSessions(Set<String> tokens) {
        return byToken([
            SELECT Id, Token__c, Max_Files__c, Max_File_Size_MB__c, Max_Total_MB__c, Allowed_Extensions__c,
                   Target_Record_Id__c, Name_Template__c, Expires_At__c, Closed__c
            FROM Stash_Session__c
            WHERE Token__c IN :tokens
            WITH SYSTEM_MODE
            FOR UPDATE
        ]);
    }

    private static Map<String, Stash_Session__c> byToken(List<Stash_Session__c> rows) {
        Map<String, Stash_Session__c> out = new Map<String, Stash_Session__c>();
        for (Stash_Session__c s : rows) {
            out.put(s.Token__c, s);
        }
        return out;
    }

    /**
     * Bytes already stored for a session.
     * @param s The session.
     * @return The total size.
     */
    public static Decimal usedBytes(Stash_Session__c s) {
        List<AggregateResult> agg = [
            SELECT SUM(Size_Bytes__c) total FROM Stash_File__c WHERE Session__c = :s.Id WITH SYSTEM_MODE
        ];
        Object v = agg.isEmpty() ? null : agg[0].get('total');
        return v == null ? 0 : (Decimal) v;
    }

    /**
     * Whether a session has run out of time.
     * @param s The session.
     * @return True when it has expired.
     */
    public static Boolean isExpired(Stash_Session__c s) {
        return s.Expires_At__c == null || s.Expires_At__c < Datetime.now();
    }

    // --------------------------------------------------- rules for each file

    /**
     * File types that can run code or scripts in a browser or on a desktop. They are refused for every
     * profile, even when a profile allows any type.
     */
    @TestVisible private static final Set<String> BLOCKED_EXTENSIONS = new Set<String>{
        'html', 'htm', 'xhtml', 'shtml', 'svg', 'js', 'mjs', 'exe', 'dll', 'bat', 'cmd', 'com', 'scr',
        'msi', 'sh', 'ps1', 'vbs', 'vbe', 'wsf', 'jar', 'php', 'asp', 'aspx', 'jsp', 'swf', 'hta',
        'lnk', 'apk', 'app', 'dmg', 'iso', 'reg'
    };

    /** What one session has used so far in the current batch. */
    public class Usage {
        /** Files already held, plus files accepted in this batch. */
        public Integer count = 0;
        /** Bytes already held, plus bytes accepted in this batch. */
        public Decimal bytes = 0;
    }

    /**
     * The file's extension, as the visitor's file name gives it.
     * @param cv The uploaded version.
     * @return The extension, or blank when there is none.
     */
    public static String extensionOf(ContentVersion cv) {
        String ext = cv.FileExtension;
        if (String.isBlank(ext) && String.isNotBlank(cv.PathOnClient) && cv.PathOnClient.contains('.')) {
            ext = cv.PathOnClient.substringAfterLast('.');
        }
        return ext;
    }

    /**
     * The reason a file is refused, checked in a fixed order.
     * @param s The session the file belongs to.
     * @param cv The file.
     * @param u What the session has used so far.
     * @return The reason, or null when the file fits.
     */
    public static String problemWith(Stash_Session__c s, ContentVersion cv, Usage u) {
        String ext = extensionOf(cv);
        if (u.count >= s.Max_Files__c) {
            return 'File limit reached (' + Integer.valueOf(s.Max_Files__c) + ' max).';
        }
        if (String.isBlank(ext) || BLOCKED_EXTENSIONS.contains(ext.toLowerCase())) {
            return 'This file type is not allowed.';
        }
        return sizeProblem(s, cv, u);
    }

    private static String sizeProblem(Stash_Session__c s, ContentVersion cv, Usage u) {
        String ext = extensionOf(cv);
        Decimal size = cv.ContentSize == null ? 0 : cv.ContentSize;
        Decimal totalCap = (s.Max_Total_MB__c == null ? 500 : s.Max_Total_MB__c) * 1024 * 1024;
        if (u.bytes + size > totalCap) {
            return 'This upload would exceed the total size allowed for one session.';
        }
        if (s.Max_File_Size_MB__c != null && cv.ContentSize != null && cv.ContentSize > s.Max_File_Size_MB__c * 1024 * 1024) {
            return 'File is larger than the ' + s.Max_File_Size_MB__c + ' MB limit.';
        }
        List<String> allowed = parseList(s.Allowed_Extensions__c);
        if (!allowed.isEmpty() && !allowed.contains(ext.toLowerCase())) {
            return 'This file type is not allowed. Allowed: ' + String.join(allowed, ', ') + '.';
        }
        return null;
    }

    // ------------------------------------------------ trigger: before insert

    /**
     * Gives every file of a known, live session its final title.
     * @param rows The ContentVersion rows being inserted.
     */
    public static void renameFiles(List<ContentVersion> rows) {
        Set<String> tokens = tokensOf(rows);
        if (tokens.isEmpty()) {
            return;
        }
        Map<String, Stash_Session__c> sessions = loadSessions(tokens);
        Map<Id, Integer> used = new Map<Id, Integer>();
        Map<Id, Integer> renamed = new Map<Id, Integer>();

        for (ContentVersion cv : rows) {
            Stash_Session__c s = sessions.get(cv.Stash_Token_fileupload__c);
            if (s == null || String.isBlank(s.Name_Template__c) || isExpired(s) || s.Closed__c == true) {
                continue;
            }
            cv.Title = fileTitle(s.Name_Template__c, originalName(cv), nextIndex(s, used, renamed));
        }
    }

    private static Integer nextIndex(Stash_Session__c s, Map<Id, Integer> used, Map<Id, Integer> renamed) {
        if (!used.containsKey(s.Id)) {
            used.put(s.Id, countUsed(s));
            renamed.put(s.Id, 0);
        }
        renamed.put(s.Id, renamed.get(s.Id) + 1);
        return used.get(s.Id) + renamed.get(s.Id);
    }

    private static String originalName(ContentVersion cv) {
        String original = cv.Title;
        if (String.isBlank(original) && String.isNotBlank(cv.PathOnClient)) {
            original = cv.PathOnClient.contains('.') ? cv.PathOnClient.substringBeforeLast('.') : cv.PathOnClient;
        }
        return original;
    }

    // ------------------------------------------------- trigger: after insert

    /**
     * When true, any upload by a Guest user without a Stash token is rejected, so the only way
     * for guests to add files is through Stash. Set to false only if other guest uploads in this org
     * (Flows, OmniStudio, ...) must keep working.
     */
    @TestVisible private static final Boolean REQUIRE_TOKEN_FOR_GUESTS = true;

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

    /**
     * Trigger entry point. Keeps the trigger file free of logic.
     */
    public static void runTrigger() {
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
        renameFiles(rows);
    }

    /** What the batch will write once every file is checked. */
    private class Batch {
        Map<Id, Usage> usage = new Map<Id, Usage>();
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
        Map<String, Stash_Session__c> sessions = lockSessions(tokens);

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
            } else if (isGuest && REQUIRE_TOKEN_FOR_GUESTS && !hasLiteTicket(cv)) {
                cv.addError('File uploads must use the Stash uploader.');
            }
        }
        return tokens;
    }

    private static void checkFile(ContentVersion cv, Stash_Session__c s, Batch b) {
        if (s == null || isExpired(s) || s.Closed__c == true) {
            cv.addError('Upload session expired. Reload the page and try again.');
            return;
        }
        if (!b.usage.containsKey(s.Id)) {
            Usage fresh = new Usage();
            fresh.count = countUsed(s);
            fresh.bytes = usedBytes(s);
            b.usage.put(s.Id, fresh);
        }
        Usage u = b.usage.get(s.Id);
        String problem = problemWith(s, cv, u);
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
        String ext = extensionOf(cv);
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

    // ----------------------------------------------------------- diagnostics

    /**
     * Runs every check.
     * @param token The session token, may be blank.
     * @param profile The profile name, may be blank.
     * @param recordId The target record id, may be blank.
     * @return One entry per check.
     */
    public static List<StashController.Check> diagnose(String token, String profile, String recordId) {
        List<StashController.Check> out = new List<StashController.Check>();
        String site = Site.getName();
        out.add(check('Running as', true, UserInfo.getUserType() + ' user, site: ' + (site == null ? '(none)' : site)));
        Stash_Profile__mdt p = checkProfile(out, profile);
        checkTarget(out, p, recordId);
        checkFieldAccess(out);
        checkSession(out, token);
        checkFiles(out, token);
        checkOrgLimits(out);
        return out;
    }

    private static StashController.Check check(String name, Boolean ok, String detail) {
        StashController.Check c = new StashController.Check();
        c.name = name;
        c.ok = ok;
        c.detail = detail;
        return c;
    }

    private static Stash_Profile__mdt checkProfile(List<StashController.Check> out, String profile) {
        try {
            Stash_Profile__mdt p = findProfile(profile);
            out.add(check('Profile', true, p.DeveloperName + ': max ' + p.Max_Files__c + ' files, '
                + p.Max_File_Size_MB__c + ' MB, objects=' + p.Allowed_Objects__c + ', template=' + p.Name_Template__c));
            return p;
        } catch (Exception e) {
            out.add(check('Profile', false, e.getMessage()));
            return null;
        }
    }

    private static void checkTarget(List<StashController.Check> out, Stash_Profile__mdt p, String recordId) {
        if (String.isBlank(recordId)) {
            out.add(check('Target record', true, 'None passed. Files stay on the session until the Attach action links them.'));
            return;
        }
        if (p == null) {
            return;
        }
        try {
            Id target = validateTarget(recordId, p);
            out.add(check('Target record', true, String.valueOf(target) + ' (' + target.getSObjectType().getDescribe().getName() + ') is allowed and exists'));
        } catch (Exception e) {
            out.add(check('Target record', false, e.getMessage() + ' (record ' + recordId + ')'));
        }
    }

    private static void checkFieldAccess(List<StashController.Check> out) {
        try {
            Schema.DescribeFieldResult f = ContentVersion.Stash_Token_fileupload__c.getDescribe();
            out.add(check('Field access: Stash Token (read)', f.isAccessible(), f.isAccessible() ? 'ok' : 'Give this user Read on Content Version > Stash Token'));
            out.add(check('Field access: Stash Token (edit)', f.isUpdateable(), f.isUpdateable() ? 'ok' : 'Give this user Edit on Content Version > Stash Token. Uploads fail without it.'));
        } catch (Exception e) {
            out.add(check('Field access: Stash Token', false, e.getMessage()));
        }
    }

    private static void checkSession(List<StashController.Check> out, String token) {
        try {
            if (String.isBlank(token)) {
                out.add(check('Session', false, 'No session token yet. Session creation failed, see the error above.'));
                return;
            }
            Stash_Session__c s = loadSession(token);
            if (s == null) {
                out.add(check('Session', false, 'Token not found in the org.'));
                return;
            }
            Long minutes = (s.Expires_At__c.getTime() - Datetime.now().getTime()) / 60000;
            out.add(check('Session', minutes > 0, 'expires in ' + minutes + ' min, '
                + Math.max(0, Integer.valueOf(s.Max_Files__c) - countUsed(s)) + ' of ' + Integer.valueOf(s.Max_Files__c) + ' files left'));
        } catch (Exception e) {
            out.add(check('Session', false, e.getMessage()));
        }
    }

    private static void checkFiles(List<StashController.Check> out, String token) {
        try {
            Stash_Session__c cur = String.isBlank(token) ? null : loadSession(token);
            if (cur == null) {
                return;
            }
            Integer viaCount = countUsed(cur);
            Integer viaList = buildState(cur).files.size();
            out.add(check('Files found for this session', viaCount > 0 && viaList > 0,
                'count query=' + viaCount + ', list query=' + viaList));
        } catch (Exception e) {
            out.add(check('Files found for this session', false, e.getMessage()));
        }
    }

    private static void checkOrgLimits(List<StashController.Check> out) {
        try {
            Map<String, System.OrgLimit> limits = System.OrgLimits.getMap();
            for (String key : new List<String>{ 'DataStorageMB', 'FileStorageMB' }) {
                if (limits.containsKey(key)) {
                    System.OrgLimit l = limits.get(key);
                    out.add(check('Org limit: ' + key, l.getValue() < l.getLimit(), 'value ' + l.getValue() + ', limit ' + l.getLimit()));
                }
            }
        } catch (Exception e) {
            out.add(check('Org limits', false, e.getMessage()));
        }
    }

    // --------------------------------------------------------- small helpers

    /**
     * Builds an error whose message the page can show to the visitor.
     * @param message The text to show.
     * @return The exception to throw.
     */
    public static AuraHandledException fail(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }

    /**
     * Splits a comma separated setting into lower case values without dots.
     * @param csv The setting text.
     * @return The cleaned values.
     */
    public static List<String> parseList(String csv) {
        List<String> out = new List<String>();
        if (String.isBlank(csv)) {
            return out;
        }
        for (String part : csv.split(',')) {
            String item = part.trim();
            item = item.startsWith('.') ? item.substring(1) : item;
            if (String.isNotBlank(item)) {
                out.add(item.toLowerCase());
            }
        }
        return out;
    }

    // ----------------------------------- field list for the Flow setup panel

    /** One field, in the shape stashFlowCombobox expects. */
    public class Field {
        /** The API name. */
        @AuraEnabled public String name;
        /** The label. */
        @AuraEnabled public String label;
        /** The data type. */
        @AuraEnabled public String type;
        /** For a lookup, the parent object. */
        @AuraEnabled public String parentObjectName;
        /** For a lookup, the relationship name. */
        @AuraEnabled public String relationshipName;
    }

    /**
     * The fields of an object.
     * @param objectName The object API name.
     * @return One entry per field, or null when the object is not found.
     */
    @AuraEnabled(cacheable=true)
    public static List<Field> getObjectFields(String objectName) {
        Schema.SObjectType token = Schema.getGlobalDescribe().get(objectName);
        if (token == null) {
            return null;
        }
        List<Field> fields = new List<Field>();
        for (Schema.SObjectField f : token.getDescribe().fields.getMap().values()) {
            Schema.DescribeFieldResult d = f.getDescribe();
            Field out = new Field();
            out.name = d.getName();
            out.label = d.getLabel();
            out.type = d.getType().name();
            if (d.getReferenceTo().size() == 1) {
                out.parentObjectName = d.getReferenceTo()[0].getDescribe().getName();
                out.relationshipName = d.getRelationshipName();
            }
            fields.add(out);
        }
        return fields;
    }
}

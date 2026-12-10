/** Builds the session state the uploader page shows: current files, remaining quota, earlier files. */
public without sharing class StashState {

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
    public static StashController.SessionState build(Stash_Session__c s) {
        StashController.SessionState st = new StashController.SessionState();
        st.token = s.Token__c;
        st.profile = s.Profile__c;
        st.expiresAt = s.Expires_At__c;
        st.maxFiles = Integer.valueOf(s.Max_Files__c);
        st.remaining = Math.max(0, st.maxFiles - StashSessions.countUsed(s));
        st.maxFileSizeMb = s.Max_File_Size_MB__c;
        st.allowedExtensions = StashUtil.parseList(s.Allowed_Extensions__c);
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
        Stash_Profile__mdt p = StashProfiles.loadProfile(s.Profile__c);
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
}

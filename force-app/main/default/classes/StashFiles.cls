/** File actions on a Stash session: removing a file the visitor uploaded. */
public without sharing class StashFiles {

    /**
     * Removes a file uploaded in this session (frees a slot). Only a file recorded against the session,
     * and not yet submitted, can be removed. Once a file has reached a record, a session token can never
     * delete it.
     * @param token The session token.
     * @param documentId The file to remove.
     */
    public static void remove(String token, String documentId) {
        if (String.isBlank(token) || String.isBlank(documentId)) {
            throw StashUtil.fail('Invalid request.');
        }
        Stash_Session__c s = openSession(token);
        List<Stash_File__c> match = [
            SELECT Id FROM Stash_File__c
            WHERE Session__c = :s.Id AND Document_Id__c = :documentId AND Attached__c = false
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (match.isEmpty()) {
            throw StashUtil.fail('This file can no longer be removed.');
        }
        delete as system match;
        delete as system new ContentDocument(Id = Id.valueOf(documentId));
        StashAudit.save(new List<Stash_Audit_Event__c>{ StashAudit.newRow(StashAudit.REMOVED, documentId, s) });
    }

    private static Stash_Session__c openSession(String token) {
        Stash_Session__c s = StashSessions.loadSession(token);
        if (s == null || s.Expires_At__c < Datetime.now() || s.Closed__c == true) {
            throw StashUtil.fail('Upload session expired. Reload the page.');
        }
        return s;
    }
}

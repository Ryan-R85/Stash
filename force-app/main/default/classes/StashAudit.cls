/**
 * The audit trail: one Stash_Audit_Event__c row for each file accepted, attached, removed or deleted.
 *
 * Rows hold ids only, never file names, because a file name can itself be personal or health information.
 * A row is saved in the same transaction as the action. If it cannot be saved, the action is undone.
 */
public without sharing class StashAudit {

    /** A file passed every check and was stored. */
    public static final String ACCEPTED = 'File accepted';
    /** A file was linked to its record. */
    public static final String ATTACHED = 'File attached';
    /** The visitor removed a file before submitting. */
    public static final String REMOVED = 'File removed by uploader';
    /** The nightly job deleted a file that never reached a record. */
    public static final String EXPIRED = 'Abandoned file deleted';

    /**
     * Builds one row. Nothing is saved yet.
     * @param action What happened.
     * @param documentId The file.
     * @param s The upload session.
     * @return The unsaved row.
     */
    public static Stash_Audit_Event__c newRow(String action, String documentId, Stash_Session__c s) {
        return new Stash_Audit_Event__c(
            Action__c = action, Document_Id__c = documentId, Record_Id__c = s.Target_Record_Id__c,
            Profile__c = s.Profile__c, Session_Id__c = s.Id
        );
    }

    /**
     * Saves rows.
     * @param rows The rows, may be empty.
     */
    public static void save(List<Stash_Audit_Event__c> rows) {
        if (!rows.isEmpty()) {
            insert as system rows;
        }
    }
}

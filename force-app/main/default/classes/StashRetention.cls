/**
 * Deletes files that were uploaded but never reached a record, once the profile's waiting time is over.
 * Runs with the nightly cleanup. A profile with a blank Delete Abandoned After Days keeps its files.
 *
 * A file is deleted only when nothing but its owner is linked to it. If staff put it on a record or in a
 * library, or its links cannot be read, it is kept. The result is written on the Abandoned Upload row.
 */
public without sharing class StashRetention {

    private static final Integer MAX_PER_RUN = 200;

    @TestVisible private static Map<String, Integer> daysOverride;

    /**
     * Deletes the abandoned files that are due.
     * @return How many files were deleted.
     */
    public static Integer purge() {
        List<Stash_Abandoned_Upload__c> due = findDue(waitingDays());
        return due.isEmpty() ? 0 : settle(due);
    }

    private static Map<String, Integer> waitingDays() {
        if (daysOverride != null) {
            return daysOverride;
        }
        Map<String, Integer> days = new Map<String, Integer>();
        for (Stash_Profile__mdt p : [
            SELECT DeveloperName, Delete_Abandoned_After_Days__c FROM Stash_Profile__mdt
            WHERE Delete_Abandoned_After_Days__c > 0 WITH SYSTEM_MODE LIMIT 50
        ]) {
            days.put(p.DeveloperName, Integer.valueOf(p.Delete_Abandoned_After_Days__c));
        }
        return days;
    }

    private static List<Stash_Abandoned_Upload__c> findDue(Map<String, Integer> days) {
        List<Stash_Abandoned_Upload__c> due = new List<Stash_Abandoned_Upload__c>();
        for (String name : days.keySet()) {
            Integer room = MAX_PER_RUN - due.size();
            if (room <= 0) {
                break;
            }
            Datetime cutoff = Datetime.now().addDays(-days.get(name));
            due.addAll([ // NOPMD - one query per profile, at most 50, because each has its own waiting time
                SELECT Id, Document_Id__c, Profile__c, Target_Record_Id__c FROM Stash_Abandoned_Upload__c
                WHERE Profile__c = :name AND Session_Ended_At__c < :cutoff AND Retention_Result__c = null
                WITH SYSTEM_MODE ORDER BY Session_Ended_At__c LIMIT :room
            ]);
        }
        return due;
    }

    private static Integer settle(List<Stash_Abandoned_Upload__c> due) {
        Set<Id> docs = new Set<Id>();
        for (Stash_Abandoned_Upload__c row : due) {
            if (String.isNotBlank(row.Document_Id__c)) {
                docs.add((Id) row.Document_Id__c);
            }
        }
        Set<Id> present = new Map<Id, ContentDocument>([SELECT Id FROM ContentDocument WHERE Id IN :docs WITH SYSTEM_MODE]).keySet();
        Set<Id> deletable = onlyOwned(docs);
        List<ContentDocument> doomed = new List<ContentDocument>();
        List<Stash_Abandoned_Upload__c> doomedRows = new List<Stash_Abandoned_Upload__c>();
        for (Stash_Abandoned_Upload__c row : due) {
            row.Retention_At__c = Datetime.now();
            Id doc = String.isBlank(row.Document_Id__c) ? null : (Id) row.Document_Id__c;
            if (doc == null || !present.contains(doc)) {
                row.Retention_Result__c = 'Already gone';
            } else if (!deletable.contains(doc)) {
                row.Retention_Result__c = 'Kept: in use';
            } else {
                doomed.add(new ContentDocument(Id = doc));
                doomedRows.add(row);
            }
        }
        Integer deleted = remove(doomed, doomedRows);
        update as system due;
        return deleted;
    }

    // Files whose only links are to users (or to the upload session that has ended). A file with no readable link is left out, so it is kept.
    private static Set<Id> onlyOwned(Set<Id> docs) {
        Set<Id> linked = new Set<Id>();
        Set<Id> inUse = new Set<Id>();
        if (!docs.isEmpty()) {
            for (ContentDocumentLink l : [
                SELECT ContentDocumentId, LinkedEntityId FROM ContentDocumentLink
                WHERE ContentDocumentId IN :docs WITH SYSTEM_MODE
            ]) {
                linked.add(l.ContentDocumentId);
                SObjectType kind = l.LinkedEntityId.getSObjectType();
                if (kind != User.SObjectType && kind != Stash_Session__c.SObjectType) {
                    inUse.add(l.ContentDocumentId);
                }
            }
        }
        linked.removeAll(inUse);
        return linked;
    }

    private static Integer remove(List<ContentDocument> docs, List<Stash_Abandoned_Upload__c> rows) {
        List<Stash_Audit_Event__c> events = new List<Stash_Audit_Event__c>();
        List<Database.DeleteResult> results = Database.delete(docs, false, AccessLevel.SYSTEM_MODE);
        for (Integer i = 0; i < results.size(); i++) {
            Boolean ok = results[i].isSuccess();
            rows[i].Retention_Result__c = ok ? 'Deleted' : 'Could not delete';
            if (ok) {
                events.add(new Stash_Audit_Event__c(
                    Action__c = StashAudit.EXPIRED, Document_Id__c = rows[i].Document_Id__c,
                    Record_Id__c = rows[i].Target_Record_Id__c, Profile__c = rows[i].Profile__c
                ));
            }
        }
        StashAudit.save(events);
        return events.size();
    }
}

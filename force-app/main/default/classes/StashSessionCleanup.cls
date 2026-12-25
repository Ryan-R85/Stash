/**
 * Deletes Stash sessions that expired more than a day ago so they don't pile up and eat storage.
 * Files stay attached to their target records. Only the link to the session is removed.
 *
 * Before a session is deleted its history is saved:
 *   - files that never reached a record go to Stash_Abandoned_Upload__c (the abandoned-uploads report)
 *   - files that did reach a record go to Stash_Upload_History__c (so the uploader can still list them)
 * A session is deleted only when ALL of its history was saved. Any session whose history could not be
 * saved is kept and tried again on the next run.
 *
 * It then deletes abandoned files whose waiting time is over.
 *
 * Schedule nightly at 3am:
 *   System.schedule('Stash session cleanup', '0 0 3 * * ?', new StashSessionCleanup());
 */
public without sharing class StashSessionCleanup implements Schedulable {

    /** Most history rows written in one run, to stay inside the 10,000-row DML limit. */
    private static final Integer MAX_ROWS_PER_RUN = 4000;
    private static final Integer MAX_SESSIONS_PER_RUN = 500;

    /**
     * Runs the cleanup when the scheduled job fires.
     * @param sc The schedule context.
     */
    public void execute(SchedulableContext sc) {
        cleanExpired();
        purge();
    }

    /**
     * Deletes expired sessions whose history was saved. Sessions whose history could not be saved are kept.
     * @return How many sessions were deleted.
     */
    public static Integer cleanExpired() {
        Datetime cutoff = Datetime.now().addDays(-1);
        List<Stash_Session__c> old = [
            SELECT Id FROM Stash_Session__c WHERE Expires_At__c < :cutoff
            WITH SYSTEM_MODE ORDER BY Expires_At__c LIMIT 2000
        ];
        if (old.isEmpty()) {
            return 0;
        }

        List<Stash_Session__c> work = withinBudget(old);

        Set<Id> keep = new Set<Id>();
        keep.addAll(recordAbandoned(work));
        keep.addAll(recordHistory(work));

        List<Stash_Session__c> deletable = new List<Stash_Session__c>();
        for (Stash_Session__c s : work) {
            if (!keep.contains(s.Id)) {
                deletable.add(s);
            }
        }
        if (!deletable.isEmpty()) {
            delete as system deletable;
        }
        if (!keep.isEmpty()) {
            System.debug(LoggingLevel.ERROR, 'Stash cleanup kept ' + keep.size() + ' session(s) because their upload history could not be saved: ' + keep); // NOPMD - admin-facing log
        }
        return deletable.size();
    }

    // Takes sessions until the row budget is used. The rest wait for the next run.
    private static List<Stash_Session__c> withinBudget(List<Stash_Session__c> old) {
        Map<Id, Integer> fileCounts = new Map<Id, Integer>();
        for (AggregateResult ar : [
            SELECT Session__c sid, COUNT(Id) n FROM Stash_File__c WHERE Session__c IN :old
            WITH SYSTEM_MODE GROUP BY Session__c
        ]) {
            fileCounts.put((Id) ar.get('sid'), (Integer) ar.get('n'));
        }
        List<Stash_Session__c> work = new List<Stash_Session__c>();
        Integer rows = 0;
        for (Stash_Session__c s : old) {
            Integer n = fileCounts.containsKey(s.Id) ? fileCounts.get(s.Id) : 0;
            if ((rows + n > MAX_ROWS_PER_RUN && !work.isEmpty()) || work.size() >= MAX_SESSIONS_PER_RUN) {
                break;
            }
            work.add(s);
            rows += n;
        }
        return work;
    }

    // Copies never-attached files into Stash_Abandoned_Upload__c (once per file).
    // Returns the sessions whose files could NOT all be saved.
    @TestVisible
    private static Set<Id> recordAbandoned(List<Stash_Session__c> sessions) {
        List<Stash_File__c> files = [
            SELECT Document_Id__c, File_Name__c, Extension__c, Size_Bytes__c, CreatedDate, Uploaded_By__c,
                   Uploaded_By__r.Name, Session__c, Session__r.Name, Session__r.Profile__c,
                   Session__r.Target_Record_Id__c, Session__r.Expires_At__c
            FROM Stash_File__c
            WHERE Session__c IN :sessions AND Attached__c = false
            WITH SYSTEM_MODE
            LIMIT 10000
        ];
        List<Stash_Abandoned_Upload__c> rows = new List<Stash_Abandoned_Upload__c>();
        List<Id> owners = new List<Id>();
        for (Stash_File__c f : files) {
            String who = f.Uploaded_By__r == null ? 'an unknown user' : f.Uploaded_By__r.Name;
            String kb = f.Size_Bytes__c == null ? 'unknown size' : String.valueOf((f.Size_Bytes__c / 1024).setScale(1)) + ' KB';
            String ended = f.Session__r.Expires_At__c == null ? 'unknown' : f.Session__r.Expires_At__c.format('yyyy-MM-dd HH:mm z');
            rows.add(new Stash_Abandoned_Upload__c(
                Document_Id__c = f.Document_Id__c,
                File_Name__c = f.File_Name__c,
                Extension__c = f.Extension__c,
                Size_Bytes__c = f.Size_Bytes__c,
                Uploaded_At__c = f.CreatedDate,
                Session_Ended_At__c = f.Session__r.Expires_At__c,
                Uploaded_By__c = f.Uploaded_By__c,
                Uploaded_By_Name__c = who,
                Profile__c = f.Session__r.Profile__c,
                Session_Number__c = f.Session__r.Name,
                Target_Record_Id__c = f.Session__r.Target_Record_Id__c,
                Details__c = 'Uploaded ' + f.CreatedDate.format('yyyy-MM-dd HH:mm:ss z') + ' by ' + who + ' (' + kb
                    + ', session ' + f.Session__r.Name + ', profile ' + f.Session__r.Profile__c
                    + '). Never linked to a record. Session ended ' + ended + '.'
            ));
            owners.add(f.Session__c);
        }
        Saved saved = new Saved();
        saved.owners = owners;
        saved.results = rows.isEmpty() ? null : Database.upsert(rows, Stash_Abandoned_Upload__c.Document_Id__c, false);
        saved.truncated = files.size() >= 10000;
        return failedSessions(saved, sessions);
    }

    // Copies files that reached a record into Stash_Upload_History__c (once per file), so the uploader can
    // still list them after their session is gone. Returns the sessions that could NOT all be saved.
    @TestVisible
    private static Set<Id> recordHistory(List<Stash_Session__c> sessions) {
        List<Stash_File__c> files = [
            SELECT Document_Id__c, File_Name__c, Extension__c, Size_Bytes__c, CreatedDate, Session__c, Uploaded_By__c,
                   Session__r.Profile__c, Session__r.Target_Record_Id__c, Session__r.Box_Key__c
            FROM Stash_File__c
            WHERE Session__c IN :sessions AND Attached__c = true
            WITH SYSTEM_MODE
            LIMIT 10000
        ];
        List<Stash_Upload_History__c> rows = new List<Stash_Upload_History__c>();
        List<Id> owners = new List<Id>();
        for (Stash_File__c f : files) {
            rows.add(new Stash_Upload_History__c(
                Document_Id__c = f.Document_Id__c,
                File_Name__c = f.File_Name__c,
                Extension__c = f.Extension__c,
                Size_Bytes__c = f.Size_Bytes__c,
                Uploaded_At__c = f.CreatedDate,
                Uploaded_By__c = f.Uploaded_By__c,
                Target_Record_Id__c = f.Session__r.Target_Record_Id__c,
                Box_Key__c = f.Session__r.Box_Key__c,
                Profile__c = f.Session__r.Profile__c
            ));
            owners.add(f.Session__c);
        }
        Saved saved = new Saved();
        saved.owners = owners;
        saved.results = rows.isEmpty() ? null : Database.upsert(rows, Stash_Upload_History__c.Document_Id__c, false);
        saved.truncated = files.size() >= 10000;
        return failedSessions(saved, sessions);
    }

    // Turns upsert results into the set of sessions to keep. owners[i] is the session of result i. If the
    // file query was cut off at its limit, every session is kept, since some files were never looked at.
    private static Set<Id> failedSessions(Saved saved, List<Stash_Session__c> sessions) {
        List<Id> owners = saved.owners;
        List<Database.UpsertResult> results = saved.results;
        Set<Id> keep = new Set<Id>();
        if (saved.truncated) {
            for (Stash_Session__c s : sessions) {
                keep.add(s.Id);
            }
            return keep;
        }
        if (results != null) {
            for (Integer i = 0; i < results.size(); i++) {
                if (!results[i].isSuccess()) {
                    keep.add(owners[i]);
                    System.debug(LoggingLevel.ERROR, 'Stash cleanup could not save history for session ' + owners[i] + ': ' + results[i].getErrors()); // NOPMD - admin-facing log
                }
            }
        }
        return keep;
    }

    /** What one history save produced: the owning session of each row, the results, and whether the file query was cut off. */
    private class Saved {
        List<Id> owners;
        List<Database.UpsertResult> results;
        Boolean truncated;
    }

    // ------------------------------------------------------- abandoned files

    // A file is deleted only when nothing but its owner is linked to it. If staff put it on a record or in a
    // library, or its links cannot be read, it is kept. The result is written on the Abandoned Upload row.
    // A profile with a blank Delete Abandoned After Days keeps its files.

    private static final Integer MAX_FILES_PER_RUN = 200;

    @TestVisible private static Map<String, Integer> daysOverride;

    /**
     * Deletes the abandoned files that are due.
     * @return How many files were deleted.
     */
    public static Integer purge() {
        List<Stash_Abandoned_Upload__c> due = findDue(waitingDays());
        return due.isEmpty() ? 0 : settleFiles(due);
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
            Integer room = MAX_FILES_PER_RUN - due.size();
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

    private static Integer settleFiles(List<Stash_Abandoned_Upload__c> due) {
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
        Integer deleted = deleteFiles(doomed, doomedRows);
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

    private static Integer deleteFiles(List<ContentDocument> docs, List<Stash_Abandoned_Upload__c> rows) {
        Integer deleted = 0;
        List<Database.DeleteResult> results = Database.delete(docs, false, AccessLevel.SYSTEM_MODE);
        for (Integer i = 0; i < results.size(); i++) {
            Boolean ok = results[i].isSuccess();
            rows[i].Retention_Result__c = ok ? 'Deleted' : 'Could not delete';
            deleted += ok ? 1 : 0;
        }
        return deleted;
    }
}

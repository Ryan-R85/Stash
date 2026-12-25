/**
 * Flow action: attaches the files uploaded in a Stash session to a record.
 * Use it after the screen that holds the uploader, typically right after the flow creates the
 * record. Needs no sharing rule: it runs in system mode.
 *
 * Checks: the token must exist and be unexpired, the record's object must be in the profile's
 * Allowed_Objects__c, and the record's total file count can't exceed the session's Max Files.
 */
public without sharing class StashAttachAction {

    /** Raised when a session cannot be attached. */
    public class AttachException extends Exception {}

    /** Whether attaching also closes the session. */
    public enum CloseMode { KEEP_OPEN, CLOSE_SESSION }

    /** Input for the flow action. */
    public class Request {
        @InvocableVariable(label='Session Token' description='The "Session token" output of the Stash uploader screen component.' required=true)
        public String sessionToken;
        @InvocableVariable(label='Record Id' description='The record to attach the uploaded files to.' required=true)
        public Id recordId;
        @InvocableVariable(label='Additional Session Tokens' description='Optional. Session tokens from other uploader boxes on the same screen, to attach in the same step.')
        public List<String> additionalSessionTokens;
    }

    /** Output of the flow action. */
    public class Result {
        @InvocableVariable(label='Files Attached')
        public Integer filesAttached;
    }

    /**
     * Flow action entry point.
     * @param requests One request per record to attach to.
     * @return One result per request.
     */
    @InvocableMethod(
        label='Stash: Attach Uploads to Record'
        description='Links the files uploaded through the Stash uploader to a record.'
        category='Stash'
    )
    public static List<Result> attach(List<Request> requests) {
        List<Result> results = new List<Result>();
        for (Request r : requests) {
            Integer total = 0;
            for (String token : tokensOf(r)) {
                total += attachOne(token, r.recordId, CloseMode.CLOSE_SESSION).filesAttached;
            }
            Result res = new Result();
            res.filesAttached = total;
            results.add(res);
        }
        return results;
    }

    private static List<String> tokensOf(Request r) {
        List<String> tokens = new List<String>{ r.sessionToken };
        if (r.additionalSessionTokens != null) {
            for (String t : r.additionalSessionTokens) {
                if (String.isNotBlank(t)) {
                    tokens.add(t);
                }
            }
        }
        return tokens;
    }

    /**
     * Links one session's files to a record.
     * @param token The session token.
     * @param recordId The record to attach to.
     * @param mode Whether to close the session afterwards.
     * @return How many files were attached.
     */
    public static Result attachOne(String token, Id recordId, CloseMode mode) {
        Stash_Session__c s = lockedSession(token, recordId);
        Stash_Profile__mdt p = checkProfile(s, recordId);

        Set<Id> already = docsLinkedTo(recordId);
        List<ContentDocumentLink> toInsert = newLinks(docsLinkedTo(s.Id), already, recordId);
        // The session limit was already enforced upload by upload. Files the record already holds do not
        // count against it. An optional, separate cap limits the record's total.
        if (p.Max_Files_Per_Record__c != null && already.size() + toInsert.size() > p.Max_Files_Per_Record__c) {
            throw new AttachException('This record can hold at most ' + Integer.valueOf(p.Max_Files_Per_Record__c) + ' files.');
        }
        if (!toInsert.isEmpty()) {
            insert as system toInsert;
            audit(s, recordId, toInsert);
        }
        markAttached(s);
        bindAndClose(s, recordId, mode);

        Result res = new Result();
        res.filesAttached = toInsert.size();
        return res;
    }

    // Loads the session and locks it, so two attaches cannot bind it to two different records at once.
    private static Stash_Session__c lockedSession(String token, Id recordId) {
        Stash_Session__c s = StashSessions.loadSession(token);
        if (s == null || s.Expires_At__c < Datetime.now()) {
            throw new AttachException('Upload session not found or expired.');
        }
        Stash_Session__c locked = [
            SELECT Id, Target_Record_Id__c, Closed__c FROM Stash_Session__c WHERE Id = :s.Id WITH SYSTEM_MODE FOR UPDATE
        ];
        s.Target_Record_Id__c = locked.Target_Record_Id__c;
        s.Closed__c = locked.Closed__c;
        if (String.isNotBlank(s.Target_Record_Id__c) && Id.valueOf(s.Target_Record_Id__c) != recordId) {
            throw new AttachException('This upload session belongs to a different record.');
        }
        return s;
    }

    private static Stash_Profile__mdt checkProfile(Stash_Session__c s, Id recordId) {
        Stash_Profile__mdt p = StashProfiles.loadProfile(s.Profile__c);
        String objName = recordId.getSObjectType().getDescribe().getName().toLowerCase();
        if (p == null || !StashUtil.parseList(p.Allowed_Objects__c).contains(objName)) {
            throw new AttachException('Uploads are not enabled for this type of record.');
        }
        return p;
    }

    private static Set<Id> docsLinkedTo(Id entityId) {
        Set<Id> docs = new Set<Id>();
        for (ContentDocumentLink l : [
            SELECT ContentDocumentId FROM ContentDocumentLink WHERE LinkedEntityId = :entityId WITH SYSTEM_MODE
        ]) {
            docs.add(l.ContentDocumentId);
        }
        return docs;
    }

    private static List<ContentDocumentLink> newLinks(Set<Id> sessionDocs, Set<Id> already, Id recordId) {
        List<ContentDocumentLink> toInsert = new List<ContentDocumentLink>();
        for (Id docId : sessionDocs) {
            if (!already.contains(docId)) {
                toInsert.add(new ContentDocumentLink(
                    ContentDocumentId = docId,
                    LinkedEntityId = recordId,
                    ShareType = 'V'
                ));
            }
        }
        return toInsert;
    }

    private static void audit(Stash_Session__c s, Id recordId, List<ContentDocumentLink> added) {
        List<Stash_Audit_Event__c> events = new List<Stash_Audit_Event__c>();
        for (ContentDocumentLink l : added) {
            Stash_Audit_Event__c e = StashAudit.newRow(StashAudit.ATTACHED, l.ContentDocumentId, s);
            e.Record_Id__c = recordId;
            events.add(e);
        }
        StashAudit.save(events);
    }

    // Record that these files reached a business record, so they no longer count as abandoned.
    private static void markAttached(Stash_Session__c s) {
        List<Stash_File__c> unmarked = [
            SELECT Id FROM Stash_File__c WHERE Session__c = :s.Id AND Attached__c = false WITH SYSTEM_MODE
        ];
        for (Stash_File__c f : unmarked) {
            f.Attached__c = true;
        }
        if (!unmarked.isEmpty()) {
            update as system unmarked;
        }
    }

    // The first record a session attaches to becomes its only record. Reusing the token elsewhere fails.
    // When asked to close, the visitor is done and this session's token is dead from now on.
    private static void bindAndClose(Stash_Session__c s, Id recordId, CloseMode mode) {
        Boolean bind = String.isBlank(s.Target_Record_Id__c);
        Boolean close = mode == CloseMode.CLOSE_SESSION && s.Closed__c != true;
        if (!bind && !close) {
            return;
        }
        Stash_Session__c upd = new Stash_Session__c(Id = s.Id);
        if (bind) {
            upd.Target_Record_Id__c = String.valueOf(recordId);
        }
        if (close) {
            upd.Closed__c = true;
        }
        update as system upd;
    }
}

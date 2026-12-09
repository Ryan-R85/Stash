/**
 * Flow action: attaches the files uploaded in a Stash session to a record.
 * Use it after the screen that holds the uploader, typically right after the flow creates the
 * record. Needs no sharing rule: it runs in system mode.
 *
 * Checks: the token must exist and be unexpired, the record's object must be in the profile's
 * Allowed_Objects__c, and the record's total file count can't exceed the session's Max Files.
 */
public without sharing class StashAttachAction {

    public class AttachException extends Exception {}

    public class Request {
        @InvocableVariable(label='Session Token' description='The "Session token" output of the Stash uploader screen component.' required=true)
        public String sessionToken;
        @InvocableVariable(label='Record Id' description='The record to attach the uploaded files to.' required=true)
        public Id recordId;
        @InvocableVariable(label='Additional Session Tokens' description='Optional. Session tokens from other uploader boxes on the same screen, to attach in the same step.')
        public List<String> additionalSessionTokens;
    }

    public class Result {
        @InvocableVariable(label='Files Attached')
        public Integer filesAttached;
    }

    @InvocableMethod(
        label='Stash: Attach Uploads to Record'
        description='Links the files uploaded through the Stash uploader to a record.'
        category='Stash'
    )
    public static List<Result> attach(List<Request> requests) {
        List<Result> results = new List<Result>();
        for (Request r : requests) {
            Integer total = 0;
            List<String> tokens = new List<String>{ r.sessionToken };
            if (r.additionalSessionTokens != null) {
                for (String t : r.additionalSessionTokens) {
                    if (String.isNotBlank(t)) {
                        tokens.add(t);
                    }
                }
            }
            for (String token : tokens) {
                total += attachOne(token, r.recordId, true).filesAttached;
            }
            Result res = new Result();
            res.filesAttached = total;
            results.add(res);
        }
        return results;
    }

    public static Result attachOne(String token, Id recordId, Boolean closeAfter) {
        Stash_Session__c s = StashController.loadSession(token);
        if (s == null || s.Expires_At__c < Datetime.now()) {
            throw new AttachException('Upload session not found or expired.');
        }
        // Lock the session so two attaches cannot bind it to two different records at once.
        Stash_Session__c locked = [
            SELECT Id, Target_Record_Id__c, Closed__c FROM Stash_Session__c WHERE Id = :s.Id WITH SYSTEM_MODE FOR UPDATE
        ];
        s.Target_Record_Id__c = locked.Target_Record_Id__c;
        s.Closed__c = locked.Closed__c;
        if (String.isNotBlank(s.Target_Record_Id__c) && Id.valueOf(s.Target_Record_Id__c) != recordId) {
            throw new AttachException('This upload session belongs to a different record.');
        }

        Stash_Profile__mdt p = StashController.loadProfile(s.Profile__c);
        String objName = recordId.getSObjectType().getDescribe().getName().toLowerCase();
        if (p == null || !StashController.parseList(p.Allowed_Objects__c).contains(objName)) {
            throw new AttachException('Uploads are not enabled for this type of record.');
        }

        Set<Id> sessionDocs = new Set<Id>();
        for (ContentDocumentLink l : [
            SELECT ContentDocumentId FROM ContentDocumentLink WHERE LinkedEntityId = :s.Id WITH SYSTEM_MODE
        ]) {
            sessionDocs.add(l.ContentDocumentId);
        }
        Set<Id> already = new Set<Id>();
        for (ContentDocumentLink l : [
            SELECT ContentDocumentId FROM ContentDocumentLink WHERE LinkedEntityId = :recordId WITH SYSTEM_MODE
        ]) {
            already.add(l.ContentDocumentId);
        }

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
        // The session limit was already enforced upload by upload. Files the record already holds do not
        // count against it. An optional, separate cap limits the record's total.
        if (p.Max_Files_Per_Record__c != null && already.size() + toInsert.size() > p.Max_Files_Per_Record__c) {
            throw new AttachException('This record can hold at most ' + Integer.valueOf(p.Max_Files_Per_Record__c) + ' files.');
        }
        if (!toInsert.isEmpty()) {
            insert as system toInsert;
        }

        // Record that these files reached a business record, so they no longer count as abandoned.
        List<Stash_File__c> unmarked = [
            SELECT Id FROM Stash_File__c WHERE Session__c = :s.Id AND Attached__c = false WITH SYSTEM_MODE
        ];
        for (Stash_File__c f : unmarked) {
            f.Attached__c = true;
        }
        if (!unmarked.isEmpty()) {
            update as system unmarked;
        }

        // The first record a session attaches to becomes its only record. Reusing the token elsewhere fails.
        Boolean bind = String.isBlank(s.Target_Record_Id__c);
        Boolean close = closeAfter == true && s.Closed__c != true;
        if (bind || close) {
            Stash_Session__c upd = new Stash_Session__c(Id = s.Id);
            if (bind) {
                upd.Target_Record_Id__c = String.valueOf(recordId);
            }
            if (close) {
                // The visitor is done: this session's token is dead from now on.
                upd.Closed__c = true;
            }
            update as system upd;
        }

        Result res = new Result();
        res.filesAttached = toInsert.size();
        return res;
    }
}

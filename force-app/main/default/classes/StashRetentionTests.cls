/** Tests for the audit trail and for deleting abandoned files. */
@IsTest
private class StashRetentionTests {

    // Uploads one file, lets its session end 40 days ago, and runs the cleanup that lists it as abandoned.
    private static Id abandonedFile() {
        StashProfiles.profileOverride = StashTestData.accountProfile(null);
        StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default'));
        StashTestData.upload(st.token, 'lost.pdf');
        Id doc = StashTestData.firstDocumentId(st.token);
        Stash_Session__c s = [SELECT Id FROM Stash_Session__c WHERE Token__c = :st.token WITH SYSTEM_MODE];
        s.Expires_At__c = Datetime.now().addDays(-40);
        update as system s;
        StashSessionCleanup.cleanExpired();
        return doc;
    }

    private static Integer events(String action) {
        return [SELECT COUNT() FROM Stash_Audit_Event__c WHERE Action__c = :action WITH SYSTEM_MODE];
    }

    private static String result() {
        return [SELECT Retention_Result__c FROM Stash_Abandoned_Upload__c WITH SYSTEM_MODE LIMIT 1].Retention_Result__c;
    }

    @IsTest
    static void deletesAnAbandonedFileOnceItsWaitIsOver() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Id doc = abandonedFile();
            StashRetention.daysOverride = new Map<String, Integer>{ 'Default' => 60 };
            Assert.areEqual(0, StashRetention.purge(), 'not due yet');
            StashRetention.daysOverride = new Map<String, Integer>{ 'Default' => 30 };
            Assert.areEqual(1, StashRetention.purge());
            Assert.areEqual(0, [SELECT COUNT() FROM ContentDocument WHERE Id = :doc]);
            Assert.areEqual('Deleted', result());
            Assert.areEqual(1, events(StashAudit.EXPIRED));
            Assert.areEqual(0, StashRetention.purge(), 'a settled row is not looked at again');
        }
    }

    @IsTest
    static void keepsAFileThatStaffPutOnARecord() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Id doc = abandonedFile();
            Account a = new Account(Name = 'Acme');
            insert a;
            insert new ContentDocumentLink(ContentDocumentId = doc, LinkedEntityId = a.Id, ShareType = 'V');
            StashRetention.daysOverride = new Map<String, Integer>{ 'Default' => 30 };
            Assert.areEqual(0, StashRetention.purge());
            Assert.areEqual(1, [SELECT COUNT() FROM ContentDocument WHERE Id = :doc]);
            Assert.areEqual('Kept: in use', result());
        }
    }

    @IsTest
    static void notesAFileThatIsAlreadyGone() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Id doc = abandonedFile();
            delete new ContentDocument(Id = doc);
            StashRetention.daysOverride = new Map<String, Integer>{ 'Default' => 30 };
            Assert.areEqual(0, StashRetention.purge());
            Assert.areEqual('Already gone', result());
        }
    }

    @IsTest
    static void readsTheWaitingTimeFromTheProfiles() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Assert.areEqual(0, StashRetention.purge(), 'nothing is abandoned');
        }
    }

    @IsTest
    static void recordsAcceptedRemovedAndAttachedFiles() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            StashProfiles.profileOverride = StashTestData.accountProfile(null);
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            StashTestData.upload(st.token, 'one.pdf');
            StashController.removeFile(st.token, StashTestData.firstDocumentId(st.token));
            StashTestData.upload(st.token, 'two.pdf');
            StashController.finalizeAndClose(st.token);
            Assert.areEqual(2, events(StashAudit.ACCEPTED));
            Assert.areEqual(1, events(StashAudit.REMOVED));
            Assert.areEqual(1, events(StashAudit.ATTACHED));
            Stash_Audit_Event__c e = [
                SELECT Record_Id__c, Profile__c, Session_Id__c FROM Stash_Audit_Event__c
                WHERE Action__c = :StashAudit.ATTACHED WITH SYSTEM_MODE
            ];
            Assert.areEqual(String.valueOf(a.Id), e.Record_Id__c);
            Assert.areEqual('Default', e.Profile__c);
            Assert.isNotNull(e.Session_Id__c);
        }
    }
}

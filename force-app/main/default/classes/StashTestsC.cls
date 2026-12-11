/** Stash security and review-fix tests. */
@IsTest
private class StashTestsC {
    @IsTest
    static void aSessionCannotTouchAnotherSessionsFile() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashProfiles.profileOverride = StashTestData.accountProfile(null);
            StashController.SessionState mine = StashController.createSession(new StashController.SessionRequest('Default'));
            StashController.SessionState theirs = StashController.createSession(new StashController.SessionRequest('Default'));
            StashTestData.upload(theirs.token, 'secret.pdf');
            Id doc = StashTestData.firstDocumentId(theirs.token);
            try {
                StashController.removeFile(mine.token, String.valueOf(doc));
                Assert.fail('files belong to the session that uploaded them');
            } catch (AuraHandledException e) {
                Assert.isTrue(true);
            }
            Assert.areEqual(0, StashController.getState(mine.token).files.size());
            Assert.areEqual(1, [SELECT COUNT() FROM ContentDocument WHERE Id = :doc]);

        }
    }

    @IsTest
    static void aForgedTokenIsRejected() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashProfiles.profileOverride = StashTestData.accountProfile(null);
            for (String bad : new List<String>{ 'nope', '', null, 'a'.repeat(5000), '%\' OR Id != null --' }) {
                try {
                    StashController.getState(bad);
                    Assert.fail('forged token accepted');
                } catch (AuraHandledException e) {
                    Assert.isTrue(true);
                }
            }

        }
    }

    @IsTest
    static void recordKeyIsRequiredWhenTheProfileAsksForOne() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme', Site = 's3cret');
            insert a;
            Account noKey = new Account(Name = 'No key set');
            insert noKey;
            Stash_Profile__mdt p = StashTestData.accountProfile(null);
            p.Record_Key_Field__c = 'Site';
            StashProfiles.profileOverride = p;

            for (List<Object> attempt : new List<List<Object>>{
                new List<Object>{ a.Id, null }, new List<Object>{ a.Id, '' },
                new List<Object>{ a.Id, 'wrong' }, new List<Object>{ a.Id, 'S3CRET' },
                new List<Object>{ noKey.Id, '' }, new List<Object>{ noKey.Id, null }
            }) {
                try {
                    StashController.createSession(new StashController.SessionRequest('Default').record((String) String.valueOf(attempt[0])).key((String) attempt[1]));
                    Assert.fail('record accepted without the right key: ' + attempt[1]);
                } catch (AuraHandledException e) {
                    Assert.areEqual('This record cannot accept uploads.', e.getMessage());
                }
            }
            Assert.isNotNull(StashController.createSession(new StashController.SessionRequest('Default').record(a.Id).key('s3cret')).token);

        }
    }

    @IsTest
    static void aRecordKeyFieldThatIsNotTextIsRefused() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            Stash_Profile__mdt p = StashTestData.accountProfile(null);
            p.Record_Key_Field__c = 'NumberOfEmployees';
            StashProfiles.profileOverride = p;
            try {
                StashController.createSession(new StashController.SessionRequest('Default').record(a.Id).key('1'));
                Assert.fail('a numeric field cannot be a key');
            } catch (AuraHandledException e) {
                Assert.isTrue(true);
            }

        }
    }

    @IsTest
    static void openSessionCapStopsSessionFloods() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Profile__mdt p = StashTestData.accountProfile(null);
            p.Max_Open_Sessions__c = 2;
            StashProfiles.profileOverride = p;
            StashController.createSession(new StashController.SessionRequest('Default'));
            StashController.createSession(new StashController.SessionRequest('Default'));
            try {
                StashController.createSession(new StashController.SessionRequest('Default'));
                Assert.fail('third open session should be refused');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('busy'));
            }

        }
    }

    @IsTest
    static void earlierFilesNeverRevealFileIds() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            Stash_Profile__mdt p = StashTestData.accountProfile(null);
            p.Show_Previous_Files__c = true;
            StashProfiles.profileOverride = p;
            StashController.SessionState first = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            StashTestData.upload(first.token, 'old.pdf');
            Id realDoc = StashTestData.firstDocumentId(first.token);
            StashController.finalizeSession(first.token);

            StashController.SessionState second = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            Assert.areEqual(1, second.previousFiles.size());
            Assert.areNotEqual(String.valueOf(realDoc), second.previousFiles[0].documentId, 'the real file id must not reach the browser');

        }
    }

    @IsTest
    static void guestPermissionSetGrantsOnlyWhatStashNeeds() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Assert.areEqual(0, [
                SELECT COUNT() FROM ObjectPermissions WHERE Parent.Name = 'Stash_Guest_Access'
            ], 'guests get no object access at all');
            Set<String> classes = new Set<String>();
            for (SetupEntityAccess a : [
                SELECT SetupEntityId FROM SetupEntityAccess
                WHERE SetupEntityType = 'ApexClass'
                AND ParentId IN (SELECT Id FROM PermissionSet WHERE Name = 'Stash_Guest_Access')
            ]) {
                classes.add(String.valueOf(a.SetupEntityId));
            }
            Assert.areEqual(2, classes.size(), 'only the controller and the attach action');
            Assert.areEqual(0, [
                SELECT COUNT() FROM PermissionSet
                WHERE Name = 'Stash_Guest_Access' AND (PermissionsModifyAllData = true OR PermissionsViewAllData = true)
            ]);

        }
    }

    @IsTest
    static void filesAlreadyOnTheRecordDoNotBlockSubmittingNewOnes() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            StashTestData.putFilesOnRecord(a.Id, 5); // the profile allows 5 files per session
            StashProfiles.profileOverride = StashTestData.accountProfile(null);
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            StashTestData.upload(st.token, 'new.pdf');
            Assert.areEqual(1, StashController.finalizeSession(st.token), 'the session limit is separate from what the record holds');

        }
    }

    @IsTest
    static void anOptionalRecordCapStillLimitsTheRecordTotal() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            StashTestData.putFilesOnRecord(a.Id, 3);
            Stash_Profile__mdt p = StashTestData.accountProfile(null);
            p.Max_Files_Per_Record__c = 3;
            StashProfiles.profileOverride = p;
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            StashTestData.upload(st.token, 'new.pdf');
            try {
                StashAttachAction.attachOne(st.token, a.Id, StashAttachAction.CloseMode.KEEP_OPEN);
                Assert.fail('the record is already at its cap');
            } catch (StashAttachAction.AttachException e) {
                Assert.isTrue(e.getMessage().contains('at most 3'));
            }

        }
    }

    @IsTest
    static void aSessionBindsToTheFirstRecordItAttachesTo() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account first = new Account(Name = 'First');
            Account second = new Account(Name = 'Second');
            insert new List<Account>{ first, second };
            StashProfiles.profileOverride = StashTestData.accountProfile(null);
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default'));
            StashTestData.upload(st.token, 'a.pdf');

            Assert.areEqual(1, StashAttachAction.attachOne(st.token, first.Id, StashAttachAction.CloseMode.CLOSE_SESSION).filesAttached);
            Assert.areEqual(String.valueOf(first.Id), [SELECT Target_Record_Id__c FROM Stash_Session__c WHERE Token__c = :st.token].Target_Record_Id__c);
            try {
                StashAttachAction.attachOne(st.token, second.Id, StashAttachAction.CloseMode.CLOSE_SESSION);
                Assert.fail('the same token must not attach to a second record');
            } catch (StashAttachAction.AttachException e) {
                Assert.isTrue(e.getMessage().contains('different record'));
            }
            Assert.areEqual(0, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :second.Id]);

        }
    }

    @IsTest
    static void cleanupKeepsASessionWhoseHistoryCouldNotBeSaved() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c good = StashTestData.session(3, Datetime.now().addDays(-3), null);
            Stash_Session__c clashA = StashTestData.session(3, Datetime.now().addDays(-3), null);
            Stash_Session__c clashB = StashTestData.session(3, Datetime.now().addDays(-3), null);
            // Two files claiming the same document id in one batch cannot be saved, so their sessions must stay.
            insert new List<Stash_File__c>{
                new Stash_File__c(Session__c = good.Id, Document_Id__c = StashTestData.fakeId('069', 2), File_Name__c = 'good.pdf', Attached__c = false),
                new Stash_File__c(Session__c = clashA.Id, Document_Id__c = StashTestData.fakeId('069', 1), File_Name__c = 'one.pdf', Attached__c = false),
                new Stash_File__c(Session__c = clashB.Id, Document_Id__c = StashTestData.fakeId('069', 1), File_Name__c = 'two.pdf', Attached__c = false)
            };

            Integer deleted = StashSessionCleanup.cleanExpired();
            Assert.areEqual(0, [SELECT COUNT() FROM Stash_Session__c WHERE Id = :good.Id], 'the session whose history was saved is deleted');
            Assert.isTrue(deleted >= 1 && deleted <= 2);
            Assert.areEqual(3 - deleted, [SELECT COUNT() FROM Stash_Session__c WHERE Id IN :new List<Id>{ good.Id, clashA.Id, clashB.Id }]);
            Assert.isTrue([SELECT COUNT() FROM Stash_Session__c WHERE Id IN :new List<Id>{ clashA.Id, clashB.Id }] >= 1, 'a session whose history failed is kept for the next run');

        }
    }

    @IsTest
    static void earlierFilesStillListAfterTheirSessionIsCleanedUp() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            Stash_Profile__mdt p = StashTestData.accountProfile(null);
            p.Show_Previous_Files__c = true;
            StashProfiles.profileOverride = p;

            StashController.SessionState first = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            StashTestData.upload(first.token, 'kept.pdf');
            StashController.finalizeAndClose(first.token);
            Stash_Session__c s = [SELECT Id FROM Stash_Session__c WHERE Token__c = :first.token];
            s.Expires_At__c = Datetime.now().addDays(-3);
            update s;

            Assert.areEqual(1, StashSessionCleanup.cleanExpired());
            Assert.areEqual(0, [SELECT COUNT() FROM Stash_Session__c WHERE Token__c = :first.token], 'the session is gone');
            Assert.areEqual(1, [SELECT COUNT() FROM Stash_Upload_History__c], 'its history was kept');

            StashController.SessionState second = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            Assert.areEqual(1, second.previousFiles.size(), 'the earlier file is still listed');
            Assert.areEqual(0, second.files.size());

        }
    }

    @IsTest static void filesWithoutALiteTicketAreNotTreatedAsLite() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            System.assertEquals(false, StashTriggerHandler.hasLiteTicket(new ContentVersion(Title = 'x')));

        }
    }

    @IsTest static void filesWithoutAnImprovedMarkerAreNotTreatedAsImproved() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            System.assertEquals(false, StashTriggerHandler.hasImprovedMarker(new ContentVersion(Title = 'x')));
            System.assertEquals(true, StashTriggerHandler.hasImprovedMarker(
                new ContentVersion(Title = 'x', ReasonForChange = 'Stash Improved upload')));
        }
    }
}

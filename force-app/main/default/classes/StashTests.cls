/** Main behaviour tests for Stash: sessions, uploads, limits and naming. */
@IsTest
private class StashTests {
    @IsTest
    static void createSessionReturnsTokenAndQuota() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').max(2));
            Assert.isNotNull(st.token);
            Assert.isTrue(st.maxFiles <= 2, 'override can only lower the limit');
            Assert.areEqual(st.maxFiles, st.remaining);
            Assert.areEqual(0, st.files.size());

        }
    }

    @IsTest
    static void unknownProfileIsRejected() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            try {
                StashController.createSession(new StashController.SessionRequest('Nope_Not_Real'));
                Assert.fail('expected exception');
            } catch (AuraHandledException e) {
                Assert.isTrue(true);
            }

        }
    }

    @IsTest
    static void recordRejectedWhenObjectNotAllowed() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            try {
                StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
                Assert.fail('expected exception');
            } catch (AuraHandledException e) {
                Assert.isTrue(true);
            }

        }
    }

    @IsTest
    static void enforcesFileLimit() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = StashTestData.liveSession(1);
            StashTestData.upload(s.Token__c, 'a.pdf');
            Assert.areEqual(0, StashController.getState(s.Token__c).remaining);
            try {
                StashTestData.upload(s.Token__c, 'b.pdf');
                Assert.fail('second file should be rejected');
            } catch (DmlException e) {
                Assert.isTrue(e.getMessage().contains('File limit reached'));
            }

        }
    }

    @IsTest
    static void rejectsDisallowedExtensionAndExpiredSession() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = StashTestData.session(5, Datetime.now().addHours(1), 'pdf,png');
            try {
                StashTestData.upload(s.Token__c, 'virus.exe');
                Assert.fail('exe should be rejected');
            } catch (DmlException e) {
                Assert.isTrue(e.getMessage().contains('not allowed'));
            }
            Stash_Session__c old = StashTestData.session(5, Datetime.now().addMinutes(-5), null);
            try {
                StashTestData.upload(old.Token__c, 'a.pdf');
                Assert.fail('expired session should be rejected');
            } catch (DmlException e) {
                Assert.isTrue(e.getMessage().contains('expired'));
            }

        }
    }

    @IsTest
    static void listsAndRemovesFiles() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = StashTestData.liveSession(3);
            StashTestData.upload(s.Token__c, 'a.pdf');
            StashController.SessionState st = StashController.getState(s.Token__c);
            Assert.areEqual(1, st.files.size());
            Assert.areEqual('a.pdf', st.files[0].name);
            Assert.areEqual(2, st.remaining);

            try {
                StashController.removeFile('wrong', st.files[0].documentId);
                Assert.fail('wrong token must not delete');
            } catch (AuraHandledException e) {
                Assert.isTrue(true);
            }
            StashController.removeFile(s.Token__c, st.files[0].documentId);
            Assert.areEqual(0, StashController.getState(s.Token__c).files.size());
            Assert.areEqual(3, StashController.getState(s.Token__c).remaining);

        }
    }

    @IsTest
    static void renamesWithIndexAndOriginal() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = StashTestData.templated('{index}_{original}');
            StashTestData.upload(s.Token__c, 'report.pdf');
            StashTestData.upload(s.Token__c, 'photo.png');
            Assert.areEqual(new List<String>{ '1_report', '2_photo' }, StashTestData.titles(s.Token__c));

        }
    }

    @IsTest
    static void templateWithoutPerFileTokenGetsIndexAppended() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = StashTestData.templated('Invoice');
            StashTestData.upload(s.Token__c, 'x.pdf');
            StashTestData.upload(s.Token__c, 'y.pdf');
            Assert.areEqual(new List<String>{ 'Invoice-1', 'Invoice-2' }, StashTestData.titles(s.Token__c));

        }
    }

    @IsTest
    static void renamesFromRecordFieldsAndVariablesAndLinksToRecord() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme Inc');
            insert a;
            StashProfiles.profileOverride = StashTestData.accountProfile('{record.Name}_{var.Region}');

            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id).vars('Region=West;Other=x'));
            StashTestData.upload(st.token, 'scan.pdf');

            Assert.areEqual(new List<String>{ 'Acme Inc_West-1' }, StashTestData.titles(st.token));
            Assert.areEqual(0, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :a.Id], 'held until the visitor proceeds');
            Assert.areEqual(1, StashController.finalizeSession(st.token));
            Assert.areEqual(1, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :a.Id]);
            Assert.areEqual(0, StashController.finalizeSession(st.token), 'second call changes nothing');
            Assert.isTrue([SELECT Attached__c FROM Stash_File__c WHERE Session__r.Token__c = :st.token].Attached__c);
            Assert.areEqual('Acme Inc_West-1.pdf', StashController.getState(st.token).files[0].name);

        }
    }

    @IsTest
    static void attachActionLinksSessionFilesToRecord() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            StashProfiles.profileOverride = StashTestData.accountProfile(null);

            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default'));
            StashTestData.upload(st.token, 'a.pdf');
            StashTestData.upload(st.token, 'b.pdf');

            StashAttachAction.Request req = new StashAttachAction.Request();
            req.sessionToken = st.token;
            req.recordId = a.Id;
            List<StashAttachAction.Result> out = StashAttachAction.attach(new List<StashAttachAction.Request>{ req });
            Assert.areEqual(2, out[0].filesAttached);
            Assert.areEqual(2, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :a.Id]);

            out = StashAttachAction.attach(new List<StashAttachAction.Request>{ req });
            Assert.areEqual(0, out[0].filesAttached);

        }
    }

    @IsTest
    static void attachActionRejectsBadSessionOrObject() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            StashAttachAction.Request req = new StashAttachAction.Request();
            req.sessionToken = 'nope';
            req.recordId = a.Id;
            try {
                StashAttachAction.attach(new List<StashAttachAction.Request>{ req });
                Assert.fail('expected exception');
            } catch (StashAttachAction.AttachException e) {
                Assert.isTrue(e.getMessage().contains('not found or expired'));
            }

            Stash_Session__c s = StashTestData.liveSession(3);
            req.sessionToken = s.Token__c;
            try {
                // Default profile has no Allowed_Objects__c
                StashAttachAction.attach(new List<StashAttachAction.Request>{ req });
                Assert.fail('expected exception');
            } catch (StashAttachAction.AttachException e) {
                Assert.isTrue(e.getMessage().contains('not enabled'));
            }

        }
    }

    @IsTest
    static void visitorSuppliedVariablesCannotPullInRecordFields() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'TopSecretName');
            insert a;
            StashProfiles.profileOverride = StashTestData.accountProfile('{var.Region}');

            // A visitor can call createSession directly, so the variable text is hostile input.
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id).vars('Region={record.Name}'));
            StashTestData.upload(st.token, 'scan.pdf');

            for (String title : StashTestData.titles(st.token)) {
                Assert.isFalse(title.contains('TopSecretName'), 'record data must not leak into a visitor-controlled name');
            }

        }
    }

    @IsTest
    static void earlierFilesAreListedButNeverLimitNewUploads() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            Stash_Profile__mdt p = StashTestData.accountProfile(null);
            p.Show_Previous_Files__c = true;
            StashProfiles.profileOverride = p;

            StashController.SessionState first = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            StashTestData.upload(first.token, 'old.pdf');
            StashController.finalizeSession(first.token);

            StashController.SessionState second = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            Assert.areEqual(0, second.files.size(), 'this visit has uploaded nothing yet');
            Assert.areEqual(1, second.previousFiles.size(), 'the earlier file is shown');
            Assert.areEqual(second.maxFiles, second.remaining, 'earlier files must not use up this visit');
            StashTestData.upload(second.token, 'new.pdf');
            Assert.areEqual(1, StashController.getState(second.token).files.size());

        }
    }

    @IsTest
    static void earlierFilesStayHiddenUnlessTheProfileTurnsThemOn() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            StashProfiles.profileOverride = StashTestData.accountProfile(null);
            StashController.SessionState first = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            StashTestData.upload(first.token, 'old.pdf');
            StashController.SessionState second = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            Assert.areEqual(0, second.previousFiles.size());

        }
    }
}

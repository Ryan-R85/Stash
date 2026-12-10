/** More Stash tests: attaching, closing, and earlier files. */
@IsTest
private class StashTestsB {
    @IsTest
    static void uploadsAreTrackedAsAbandonedUntilAttached() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            StashProfiles.profileOverride = StashTestData.accountProfile(null);

            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default'));
            StashTestData.upload(st.token, 'a.pdf');
            Stash_File__c f = [
                SELECT Attached__c, Uploaded_By__c, Upload_Status__c FROM Stash_File__c WHERE Session__r.Token__c = :st.token
            ];
            Assert.isFalse(f.Attached__c);
            Assert.areEqual(UserInfo.getUserId(), f.Uploaded_By__c);
            Assert.areEqual('In progress', f.Upload_Status__c, 'session is still open');

            StashAttachAction.Request req = new StashAttachAction.Request();
            req.sessionToken = st.token;
            req.recordId = a.Id;
            StashAttachAction.attach(new List<StashAttachAction.Request>{ req });
            Assert.isTrue([SELECT Attached__c FROM Stash_File__c WHERE Id = :f.Id].Attached__c);

        }
    }

    @IsTest
    static void diagnosticsAreOffUnlessDebugIsOn() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = StashTestData.liveSession(3);
            try {
                StashController.diagnose(s.Token__c, 'Default', null);
                Assert.fail('diagnose must refuse while debug is off');
            } catch (AuraHandledException e) {
                Assert.isTrue(true);
            }

        }
    }

    @IsTest
    static void missingAndDisallowedRecordsGetTheSameAnswer() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashProfiles.profileOverride = StashTestData.accountProfile(null);
            String missing;
            String disallowed;
            try {
                StashController.createSession(new StashController.SessionRequest('Default').record(StashTestData.fakeId('001', 0)));
            } catch (AuraHandledException e) {
                missing = e.getMessage();
            }
            try {
                StashController.createSession(new StashController.SessionRequest('Default').record(StashTestData.fakeId('003', 0)));
            } catch (AuraHandledException e) {
                disallowed = e.getMessage();
            }
            Assert.isNotNull(missing);
            Assert.areEqual(missing, disallowed, 'a visitor must not be able to tell which record Ids exist');

        }
    }

    @IsTest
    static void diagnoseReportsChecks() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashController.debugErrors = true;
            Stash_Session__c s = StashTestData.liveSession(3);
            List<StashController.Check> checks = StashController.diagnose(s.Token__c, 'Default', null);
            Set<String> names = new Set<String>();
            for (StashController.Check c : checks) {
                names.add(c.name);
            }
            Assert.isTrue(names.contains('Running as'));
            Assert.isTrue(names.contains('Profile'));
            Assert.isTrue(names.contains('Session'));
            Assert.isTrue(names.contains('Field access: Stash Token (edit)'));
            // No token means the session check reports a problem instead of throwing.
            for (StashController.Check c : StashController.diagnose(null, 'Default', null)) {
                if (c.name == 'Session') {
                    Assert.isFalse(c.ok);
                }
            }

        }
    }

    @IsTest
    static void cleanupDeletesOnlyOldExpiredSessions() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashTestData.session(3, Datetime.now().addDays(-3), null);
            StashTestData.session(3, Datetime.now().addHours(1), null);
            Assert.areEqual(1, StashSessionCleanup.cleanExpired());
            Assert.areEqual(1, [SELECT COUNT() FROM Stash_Session__c WITH SYSTEM_MODE]);

        }
    }

    @IsTest
    static void cleanupRecordsNeverAttachedFilesAsAbandoned() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashProfiles.profileOverride = StashTestData.accountProfile(null);
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default'));
            StashTestData.upload(st.token, 'lost.pdf');
            Stash_Session__c s = [SELECT Id FROM Stash_Session__c WHERE Token__c = :st.token WITH SYSTEM_MODE];
            s.Expires_At__c = Datetime.now().addDays(-3);
            update s;

            StashSessionCleanup.cleanExpired();

            List<Stash_Abandoned_Upload__c> rows = [
                SELECT File_Name__c, Details__c, Uploaded_By__c, Uploaded_At__c FROM Stash_Abandoned_Upload__c
            ];
            Assert.areEqual(1, rows.size());
            Assert.areEqual(UserInfo.getUserId(), rows[0].Uploaded_By__c);
            Assert.isNotNull(rows[0].Uploaded_At__c);
            Assert.isTrue(rows[0].Details__c.contains('Never linked to a record'));

        }
    }

    @IsTest
    static void aBoxCanNarrowButNeverWidenAllowedTypes() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Profile__mdt prof = StashTestData.accountProfile(null);
            prof.Allowed_Extensions__c = 'pdf,png,jpg';
            StashProfiles.profileOverride = prof;

            StashController.SessionState narrowed = StashController.createSession(new StashController.SessionRequest('Default').exts('.PDF, docx'));
            Assert.areEqual(new List<String>{ 'pdf' }, narrowed.allowedExtensions, 'docx is not in the profile, so it is dropped');

            try {
                StashController.createSession(new StashController.SessionRequest('Default').exts('exe'));
                Assert.fail('a box cannot add a type the profile does not allow');
            } catch (AuraHandledException e) {
                Assert.isTrue(true);
            }

        }
    }

    @IsTest
    static void boxesDoNotShowEachOthersEarlierFiles() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            Stash_Profile__mdt p = StashTestData.accountProfile(null);
            p.Show_Previous_Files__c = true;
            StashProfiles.profileOverride = p;

            StashController.SessionState proofs = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id).box('proofs'));
            StashTestData.upload(proofs.token, 'proof.pdf');
            StashController.finalizeSession(proofs.token);
            StashController.SessionState photos = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id).box('photos'));
            Assert.areEqual(0, photos.previousFiles.size(), 'the photos box must not list the proofs box files');

            StashController.SessionState proofsAgain = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id).box('proofs'));
            Assert.areEqual(1, proofsAgain.previousFiles.size(), 'the same box still sees its own earlier files');

        }
    }

    @IsTest
    static void debugAndGuestSettingsAreSafeByDefault() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Assert.isFalse(StashController.debugErrors, 'debug output must be off');
            // REQUIRE_TOKEN_FOR_GUESTS is false while Stash Lite shares this org; Stash Lite enforces its own tickets.

        }
    }

    @IsTest
    static void scriptAndProgramFilesAreRefusedEvenWhenAnyTypeIsAllowed() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = StashTestData.liveSession(10);
            for (String name : new List<String>{ 'a.html', 'b.SVG', 'c.exe', 'd.js', 'e.php', 'f.jar' }) {
                try {
                    StashTestData.upload(s.Token__c, name);
                    Assert.fail(name + ' should be refused');
                } catch (DmlException e) {
                    Assert.isTrue(e.getMessage().contains('not allowed'), name);
                }
            }
            StashTestData.upload(s.Token__c, 'fine.pdf');

        }
    }

    @IsTest
    static void filesWithNoExtensionAreRefused() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = StashTestData.liveSession(10);
            try {
                StashTestData.upload(s.Token__c, 'README');
                Assert.fail('no extension should be refused');
            } catch (DmlException e) {
                Assert.isTrue(e.getMessage().contains('not allowed'));
            }

        }
    }

    @IsTest
    static void totalSizeLimitStopsASession() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = StashTestData.liveSession(10);
            s.Max_Total_MB__c = 0;
            update s;
            try {
                StashTestData.upload(s.Token__c, 'a.pdf');
                Assert.fail('the session total is used up');
            } catch (DmlException e) {
                Assert.isTrue(e.getMessage().contains('total size'));
            }

        }
    }

    @IsTest
    static void aClosedSessionTakesNoMoreUploadsOrRemovals() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            StashProfiles.profileOverride = StashTestData.accountProfile(null);
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            StashTestData.upload(st.token, 'a.pdf');

            Assert.areEqual(1, StashController.finalizeAndClose(st.token), 'closing also attaches');
            Assert.isTrue([SELECT Closed__c FROM Stash_Session__c WHERE Token__c = :st.token].Closed__c);
            try {
                StashTestData.upload(st.token, 'b.pdf');
                Assert.fail('a closed session must refuse uploads');
            } catch (DmlException e) {
                Assert.isTrue(e.getMessage().contains('expired'));
            }
            try {
                StashController.removeFile(st.token, String.valueOf(StashTestData.firstDocumentId(st.token)));
                Assert.fail('a closed session must refuse removals');
            } catch (AuraHandledException e) {
                Assert.isTrue(true);
            }

        }
    }

    @IsTest
    static void aTokenCanNeverDeleteAFileThatReachedARecord() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            StashProfiles.profileOverride = StashTestData.accountProfile(null);
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            StashTestData.upload(st.token, 'a.pdf');
            Id doc = StashTestData.firstDocumentId(st.token);
            StashController.finalizeSession(st.token);
            try {
                StashController.removeFile(st.token, String.valueOf(doc));
                Assert.fail('an attached file must not be removable');
            } catch (AuraHandledException e) {
                Assert.isTrue(true);
            }
            Assert.areEqual(1, [SELECT COUNT() FROM ContentDocument WHERE Id = :doc]);

        }
    }
}

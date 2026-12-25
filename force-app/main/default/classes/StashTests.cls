/** Tests for Stash. */
@IsTest
private class StashTests {

    // ------------------------------------------------------------- test data

    /**
     * Builds a well-formed 18 character Id string that points at no real record.
     * @param prefix The three character object prefix.
     * @param n A number that makes the id different.
     * @return The id text.
     */
    public static String fakeId(String prefix, Integer n) {
        return prefix + String.valueOf(n).leftPad(12, '0') + 'AAA';
    }

    /**
     * Saves a session with the given limits and allowed file types.
     * @param maxFiles The file cap.
     * @param expires When the session ends.
     * @param extensions The allowed types, may be null.
     * @return The saved session.
     */
    public static Stash_Session__c session(Integer maxFiles, Datetime expires, String extensions) {
        Stash_Session__c s = draft(maxFiles, expires);
        s.Allowed_Extensions__c = extensions;
        insert as system s;
        return s;
    }

    /**
     * Saves a live session (one hour left, five files) with a name template.
     * @param template The name template.
     * @return The saved session.
     */
    public static Stash_Session__c templated(String template) {
        Stash_Session__c s = draft(5, Datetime.now().addHours(1));
        s.Name_Template__c = template;
        insert as system s;
        return s;
    }

    private static Stash_Session__c draft(Integer maxFiles, Datetime expires) {
        return new Stash_Session__c(
            Token__c = 'tok' + String.valueOf(Math.random()).substring(2, 12),
            Profile__c = 'Default',
            Max_Files__c = maxFiles,
            Max_File_Size_MB__c = 5,
            Expires_At__c = expires
        );
    }

    /**
     * Saves a session that is open for another hour.
     * @param maxFiles The file cap.
     * @return The saved session.
     */
    public static Stash_Session__c liveSession(Integer maxFiles) {
        return session(maxFiles, Datetime.now().addHours(1), null);
    }

    /**
     * Uploads a small file under a session token.
     * @param token The session token.
     * @param name The file name.
     */
    public static void upload(String token, String name) {
        Database.insert(new ContentVersion(
            Title = name.substringBeforeLast('.'),
            PathOnClient = name,
            VersionData = Blob.valueOf('hello'),
            Stash_Token_fileupload__c = token
        ), AccessLevel.SYSTEM_MODE);
    }

    /**
     * The titles of the files uploaded under a token, oldest first.
     * @param token The session token.
     * @return The titles.
     */
    public static List<String> titles(String token) {
        List<String> out = new List<String>();
        for (ContentVersion cv : [
            SELECT Title FROM ContentVersion WHERE Stash_Token_fileupload__c = :token
            WITH SYSTEM_MODE ORDER BY CreatedDate, Id
        ]) {
            out.add(cv.Title);
        }
        return out;
    }

    /**
     * A profile that allows uploads to Account records.
     * @param template The name template, may be null.
     * @return The unsaved profile.
     */
    public static Stash_Profile__mdt accountProfile(String template) {
        return new Stash_Profile__mdt(
            DeveloperName = 'Default',
            Allowed_Objects__c = 'Account',
            Max_Files__c = 5,
            Max_File_Size_MB__c = 10,
            Session_Minutes__c = 60,
            Name_Template__c = template
        );
    }

    /**
     * The first file uploaded under a token.
     * @param token The session token.
     * @return The ContentDocument id.
     */
    public static Id firstDocumentId(String token) {
        return [SELECT ContentDocumentId FROM ContentVersion WHERE Stash_Token_fileupload__c = :token LIMIT 1].ContentDocumentId;
    }

    /**
     * Puts some files directly on a record.
     * @param recordId The record.
     * @param count How many files.
     */
    public static void putFilesOnRecord(Id recordId, Integer count) {
        List<ContentVersion> rows = new List<ContentVersion>();
        for (Integer i = 0; i < count; i++) {
            rows.add(new ContentVersion(
                Title = 'existing' + i, PathOnClient = 'existing' + i + '.pdf',
                VersionData = Blob.valueOf('x'), FirstPublishLocationId = recordId
            ));
        }
        insert rows;
    }

    // -------------------------------------------------------- main behaviour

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
            Stash_Session__c s = liveSession(1);
            upload(s.Token__c, 'a.pdf');
            Assert.areEqual(0, StashController.getState(s.Token__c).remaining);
            try {
                upload(s.Token__c, 'b.pdf');
                Assert.fail('second file should be rejected');
            } catch (DmlException e) {
                Assert.isTrue(e.getMessage().contains('File limit reached'));
            }

        }
    }

    @IsTest
    static void rejectsDisallowedExtensionAndExpiredSession() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = session(5, Datetime.now().addHours(1), 'pdf,png');
            try {
                upload(s.Token__c, 'virus.exe');
                Assert.fail('exe should be rejected');
            } catch (DmlException e) {
                Assert.isTrue(e.getMessage().contains('not allowed'));
            }
            Stash_Session__c old = session(5, Datetime.now().addMinutes(-5), null);
            try {
                upload(old.Token__c, 'a.pdf');
                Assert.fail('expired session should be rejected');
            } catch (DmlException e) {
                Assert.isTrue(e.getMessage().contains('expired'));
            }

        }
    }

    @IsTest
    static void listsAndRemovesFiles() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = liveSession(3);
            upload(s.Token__c, 'a.pdf');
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
            Stash_Session__c s = templated('{index}_{original}');
            upload(s.Token__c, 'report.pdf');
            upload(s.Token__c, 'photo.png');
            Assert.areEqual(new List<String>{ '1_report', '2_photo' }, titles(s.Token__c));

        }
    }

    @IsTest
    static void templateWithoutPerFileTokenGetsIndexAppended() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = templated('Invoice');
            upload(s.Token__c, 'x.pdf');
            upload(s.Token__c, 'y.pdf');
            Assert.areEqual(new List<String>{ 'Invoice-1', 'Invoice-2' }, titles(s.Token__c));

        }
    }

    @IsTest
    static void renamesFromRecordFieldsAndVariablesAndLinksToRecord() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme Inc');
            insert a;
            StashService.profileOverride = accountProfile('{record.Name}_{var.Region}');

            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id).vars('Region=West;Other=x'));
            upload(st.token, 'scan.pdf');

            Assert.areEqual(new List<String>{ 'Acme Inc_West-1' }, titles(st.token));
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
            StashService.profileOverride = accountProfile(null);

            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default'));
            upload(st.token, 'a.pdf');
            upload(st.token, 'b.pdf');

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

            Stash_Session__c s = liveSession(3);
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
            StashService.profileOverride = accountProfile('{var.Region}');

            // A visitor can call createSession directly, so the variable text is hostile input.
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id).vars('Region={record.Name}'));
            upload(st.token, 'scan.pdf');

            for (String title : titles(st.token)) {
                Assert.isFalse(title.contains('TopSecretName'), 'record data must not leak into a visitor-controlled name');
            }

        }
    }

    @IsTest
    static void earlierFilesAreListedButNeverLimitNewUploads() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            Stash_Profile__mdt p = accountProfile(null);
            p.Show_Previous_Files__c = true;
            StashService.profileOverride = p;

            StashController.SessionState first = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            upload(first.token, 'old.pdf');
            StashController.finalizeSession(first.token);

            StashController.SessionState second = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            Assert.areEqual(0, second.files.size(), 'this visit has uploaded nothing yet');
            Assert.areEqual(1, second.previousFiles.size(), 'the earlier file is shown');
            Assert.areEqual(second.maxFiles, second.remaining, 'earlier files must not use up this visit');
            upload(second.token, 'new.pdf');
            Assert.areEqual(1, StashController.getState(second.token).files.size());

        }
    }

    @IsTest
    static void earlierFilesStayHiddenUnlessTheProfileTurnsThemOn() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            StashService.profileOverride = accountProfile(null);
            StashController.SessionState first = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            upload(first.token, 'old.pdf');
            StashController.SessionState second = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            Assert.areEqual(0, second.previousFiles.size());

        }
    }

    // ----------------------------------------------------- rules and cleanup

    @IsTest
    static void uploadsAreTrackedAsAbandonedUntilAttached() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            StashService.profileOverride = accountProfile(null);

            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default'));
            upload(st.token, 'a.pdf');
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
            Stash_Session__c s = liveSession(3);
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
            StashService.profileOverride = accountProfile(null);
            String missing;
            String disallowed;
            try {
                StashController.createSession(new StashController.SessionRequest('Default').record(fakeId('001', 0)));
            } catch (AuraHandledException e) {
                missing = e.getMessage();
            }
            try {
                StashController.createSession(new StashController.SessionRequest('Default').record(fakeId('003', 0)));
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
            Stash_Session__c s = liveSession(3);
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
            session(3, Datetime.now().addDays(-3), null);
            session(3, Datetime.now().addHours(1), null);
            Assert.areEqual(1, StashSessionCleanup.cleanExpired());
            Assert.areEqual(1, [SELECT COUNT() FROM Stash_Session__c WITH SYSTEM_MODE]);

        }
    }

    @IsTest
    static void cleanupRecordsNeverAttachedFilesAsAbandoned() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashService.profileOverride = accountProfile(null);
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default'));
            upload(st.token, 'lost.pdf');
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
            Stash_Profile__mdt prof = accountProfile(null);
            prof.Allowed_Extensions__c = 'pdf,png,jpg';
            StashService.profileOverride = prof;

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
            Stash_Profile__mdt p = accountProfile(null);
            p.Show_Previous_Files__c = true;
            StashService.profileOverride = p;

            StashController.SessionState proofs = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id).box('proofs'));
            upload(proofs.token, 'proof.pdf');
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
            Assert.isTrue(StashService.REQUIRE_TOKEN_FOR_GUESTS, 'guest uploads must need a token');

        }
    }

    @IsTest
    static void scriptAndProgramFilesAreRefusedEvenWhenAnyTypeIsAllowed() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = liveSession(10);
            for (String name : new List<String>{ 'a.html', 'b.SVG', 'c.exe', 'd.js', 'e.php', 'f.jar' }) {
                try {
                    upload(s.Token__c, name);
                    Assert.fail(name + ' should be refused');
                } catch (DmlException e) {
                    Assert.isTrue(e.getMessage().contains('not allowed'), name);
                }
            }
            upload(s.Token__c, 'fine.pdf');

        }
    }

    @IsTest
    static void filesWithNoExtensionAreRefused() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = liveSession(10);
            try {
                upload(s.Token__c, 'README');
                Assert.fail('no extension should be refused');
            } catch (DmlException e) {
                Assert.isTrue(e.getMessage().contains('not allowed'));
            }

        }
    }

    @IsTest
    static void totalSizeLimitStopsASession() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = liveSession(10);
            s.Max_Total_MB__c = 0;
            update s;
            try {
                upload(s.Token__c, 'a.pdf');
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
            StashService.profileOverride = accountProfile(null);
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            upload(st.token, 'a.pdf');

            Assert.areEqual(1, StashController.finalizeAndClose(st.token), 'closing also attaches');
            Assert.isTrue([SELECT Closed__c FROM Stash_Session__c WHERE Token__c = :st.token].Closed__c);
            try {
                upload(st.token, 'b.pdf');
                Assert.fail('a closed session must refuse uploads');
            } catch (DmlException e) {
                Assert.isTrue(e.getMessage().contains('expired'));
            }
            try {
                StashController.removeFile(st.token, String.valueOf(firstDocumentId(st.token)));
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
            StashService.profileOverride = accountProfile(null);
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            upload(st.token, 'a.pdf');
            Id doc = firstDocumentId(st.token);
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

    // -------------------------------- isolation between sessions and records

    @IsTest
    static void aSessionCannotTouchAnotherSessionsFile() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashService.profileOverride = accountProfile(null);
            StashController.SessionState mine = StashController.createSession(new StashController.SessionRequest('Default'));
            StashController.SessionState theirs = StashController.createSession(new StashController.SessionRequest('Default'));
            upload(theirs.token, 'secret.pdf');
            Id doc = firstDocumentId(theirs.token);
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
            StashService.profileOverride = accountProfile(null);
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
            Stash_Profile__mdt p = accountProfile(null);
            p.Record_Key_Field__c = 'Site';
            StashService.profileOverride = p;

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
            Stash_Profile__mdt p = accountProfile(null);
            p.Record_Key_Field__c = 'NumberOfEmployees';
            StashService.profileOverride = p;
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
            Stash_Profile__mdt p = accountProfile(null);
            p.Max_Open_Sessions__c = 2;
            StashService.profileOverride = p;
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
            Stash_Profile__mdt p = accountProfile(null);
            p.Show_Previous_Files__c = true;
            StashService.profileOverride = p;
            StashController.SessionState first = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            upload(first.token, 'old.pdf');
            Id realDoc = firstDocumentId(first.token);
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
            putFilesOnRecord(a.Id, 5); // the profile allows 5 files per session
            StashService.profileOverride = accountProfile(null);
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            upload(st.token, 'new.pdf');
            Assert.areEqual(1, StashController.finalizeSession(st.token), 'the session limit is separate from what the record holds');

        }
    }

    @IsTest
    static void anOptionalRecordCapStillLimitsTheRecordTotal() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            putFilesOnRecord(a.Id, 3);
            Stash_Profile__mdt p = accountProfile(null);
            p.Max_Files_Per_Record__c = 3;
            StashService.profileOverride = p;
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            upload(st.token, 'new.pdf');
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
            StashService.profileOverride = accountProfile(null);
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default'));
            upload(st.token, 'a.pdf');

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
            Stash_Session__c good = session(3, Datetime.now().addDays(-3), null);
            Stash_Session__c clashA = session(3, Datetime.now().addDays(-3), null);
            Stash_Session__c clashB = session(3, Datetime.now().addDays(-3), null);
            // Two files claiming the same document id in one batch cannot be saved, so their sessions must stay.
            insert new List<Stash_File__c>{
                new Stash_File__c(Session__c = good.Id, Document_Id__c = fakeId('069', 2), File_Name__c = 'good.pdf', Attached__c = false),
                new Stash_File__c(Session__c = clashA.Id, Document_Id__c = fakeId('069', 1), File_Name__c = 'one.pdf', Attached__c = false),
                new Stash_File__c(Session__c = clashB.Id, Document_Id__c = fakeId('069', 1), File_Name__c = 'two.pdf', Attached__c = false)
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
            Stash_Profile__mdt p = accountProfile(null);
            p.Show_Previous_Files__c = true;
            StashService.profileOverride = p;

            StashController.SessionState first = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            upload(first.token, 'kept.pdf');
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
            System.assertEquals(false, StashService.hasLiteTicket(new ContentVersion(Title = 'x')));

        }
    }

    // ----------------------------------------------------------- error paths

    private static Stash_Session__c makeSession(Datetime expires, Boolean closed, String target) {
        Stash_Session__c s = new Stash_Session__c(
            Token__c = 'cov' + String.valueOf(Math.random()).substring(2, 12),
            Profile__c = 'Default',
            Max_Files__c = 3,
            Max_File_Size_MB__c = 5,
            Target_Record_Id__c = target,
            Expires_At__c = expires,
            Closed__c = closed
        );
        insert as system s;
        return s;
    }

    private static Stash_Session__c liveSession() {
        return makeSession(Datetime.now().addHours(1), false, null);
    }

    private static Stash_Profile__mdt accountProfile() {
        return new Stash_Profile__mdt(
            DeveloperName = 'Default',
            Allowed_Objects__c = 'Account',
            Max_Files__c = 5,
            Max_File_Size_MB__c = 10,
            Session_Minutes__c = 60
        );
    }

    private static Boolean refused(StashController.SessionRequest request) {
        try {
            StashController.createSession(request);
            return false;
        } catch (AuraHandledException e) {
            return true;
        }
    }

    @IsTest
    static void oversizedInputsAreRefused() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Assert.isTrue(refused(new StashController.SessionRequest('Default').vars('a'.repeat(2001))), 'variables too long');
            Assert.isTrue(refused(new StashController.SessionRequest('Default').box('b'.repeat(201))), 'box id too long');
            Assert.isTrue(refused(new StashController.SessionRequest('Default').key('k'.repeat(256))), 'record key too long');
            Assert.isTrue(refused(new StashController.SessionRequest('Default').exts('p'.repeat(501))), 'file types too long');
            Assert.isFalse(refused(new StashController.SessionRequest('Default').vars('ok').box('box').exts('pdf')), 'normal input is accepted');

        }
    }

    @IsTest
    static void getStateRefusesUnknownOrEmptyTokens() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            for (String token : new List<String>{ 'not-a-token', '', null }) {
                try {
                    StashController.getState(token);
                    Assert.fail('expected an error for token ' + token);
                } catch (AuraHandledException e) {
                    Assert.isNotNull(e.getMessage());
                }
            }

        }
    }

    @IsTest
    static void getStateReturnsFilesForALiveSession() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c s = liveSession();
            upload(s.Token__c, 'one.pdf');
            StashController.SessionState st = StashController.getState(s.Token__c);
            Assert.areEqual(1, st.files.size());
            Assert.areEqual(2, st.remaining);
            Assert.areEqual('Default', st.profile);

        }
    }

    @IsTest
    static void finalizeSessionHandlesExpiredAndUntargetedSessions() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c expired = makeSession(Datetime.now().addHours(-1), false, null);
            try {
                StashController.finalizeSession(expired.Token__c);
                Assert.fail('an expired session cannot be finalized');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('expired'));
            }
            try {
                StashController.finalizeAndClose('missing-token');
                Assert.fail('an unknown session cannot be finalized');
            } catch (AuraHandledException e) {
                Assert.isNotNull(e.getMessage());
            }
            Stash_Session__c noTarget = liveSession();
            Assert.areEqual(0, StashController.finalizeSession(noTarget.Token__c), 'nothing to attach to');

        }
    }

    @IsTest
    static void removeFileRefusesBadRequests() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Session__c live = liveSession();
            Stash_Session__c closed = makeSession(Datetime.now().addHours(1), true, null);
            Stash_Session__c expired = makeSession(Datetime.now().addHours(-1), false, null);
            List<List<String>> bad = new List<List<String>>{
                new List<String>{ '', fakeId('069', 1) },
                new List<String>{ live.Token__c, '' },
                new List<String>{ 'unknown-token', fakeId('069', 1) },
                new List<String>{ closed.Token__c, fakeId('069', 1) },
                new List<String>{ expired.Token__c, fakeId('069', 1) },
                new List<String>{ live.Token__c, fakeId('069', 1) }
            };
            for (List<String> pair : bad) {
                try {
                    StashController.removeFile(pair[0], pair[1]);
                    Assert.fail('expected a refusal for ' + pair);
                } catch (AuraHandledException e) {
                    Assert.isNotNull(e.getMessage());
                }
            }

        }
    }

    @IsTest
    static void unexpectedErrorsAreGenericUnlessDebugIsOn() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            // A file row with a document id that is not a real id makes the delete fail in an unexpected way.
            Stash_Session__c s = liveSession();
            insert as system new Stash_File__c(
                Session__c = s.Id, Document_Id__c = 'notanid', File_Name__c = 'x.pdf', Attached__c = false
            );
            try {
                StashController.removeFile(s.Token__c, 'notanid');
                Assert.fail('expected an error');
            } catch (AuraHandledException e) {
                Assert.areEqual('Could not remove the file.', e.getMessage());
            }

            // The first attempt already removed the row before it failed, so put it back.
            insert as system new Stash_File__c(
                Session__c = s.Id, Document_Id__c = 'notanid', File_Name__c = 'x.pdf', Attached__c = false
            );
            StashController.debugErrors = true;
            try {
                StashController.removeFile(s.Token__c, 'notanid');
                Assert.fail('expected an error');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().startsWith('Could not remove the file.'));
                Assert.isTrue(e.getMessage().length() > 'Could not remove the file.'.length(), 'debug adds detail');
            }

        }
    }

    @IsTest
    static void getStateAndFinalizeSurviveABadTargetId() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Profile__mdt p = accountProfile();
            p.Show_Previous_Files__c = true;
            StashService.profileOverride = p;
            Stash_Session__c s = makeSession(Datetime.now().addHours(1), false, 'notanid');
            try {
                StashController.getState(s.Token__c);
                Assert.fail('a bad target id must not be returned as a state');
            } catch (AuraHandledException e) {
                Assert.areEqual('Could not load the upload session.', e.getMessage());
            }
            try {
                StashController.finalizeSession(s.Token__c);
                Assert.fail('a bad target id must not be finalized');
            } catch (AuraHandledException e) {
                Assert.areEqual('Could not finish the upload.', e.getMessage());
            }

        }
    }

    @IsTest
    static void diagnoseWorksOnlyInDebugMode() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            try {
                StashController.diagnose(null, 'Default', null);
                Assert.fail('diagnostics must be off by default');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('turned off'));
            }

        }
    }

    @IsTest
    static void diagnoseReportsTargetSessionAndFiles() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashController.debugErrors = true;
            StashService.profileOverride = accountProfile();
            Account a = new Account(Name = 'Acme');
            insert a;
            Stash_Session__c s = liveSession();
            upload(s.Token__c, 'one.pdf');

            Map<String, StashController.Check> good = byName(StashController.diagnose(s.Token__c, 'Default', a.Id));
            Assert.isTrue(good.get('Target record').ok);
            Assert.isTrue(good.get('Session').ok);
            Assert.isTrue(good.get('Files found for this session').ok);

            Map<String, StashController.Check> badTarget = byName(StashController.diagnose(s.Token__c, 'Default', fakeId('003', 0)));
            Assert.isFalse(badTarget.get('Target record').ok);

            Map<String, StashController.Check> unknown = byName(StashController.diagnose('unknown-token', 'Default', null));
            Assert.isFalse(unknown.get('Session').ok);

            Map<String, StashController.Check> noProfile = byName(StashController.diagnose(s.Token__c, null, null));
            Assert.isTrue(noProfile.containsKey('Profile'));

        }
    }

    @IsTest
    static void diagnoseReportsAProfileThatDoesNotExist() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashController.debugErrors = true;
            Map<String, StashController.Check> checks = byName(StashController.diagnose(null, 'Nope_Not_Real', null));
            Assert.isFalse(checks.get('Profile').ok);

        }
    }

    @IsTest
    static void parseListAndBoxKeyHandleEdgeCases() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Assert.areEqual(new List<String>{ 'pdf', 'png' }, StashService.parseList(' .PDF, ,png,'));
            Assert.isTrue(StashService.parseList(null).isEmpty());
            Assert.isTrue(StashService.parseList('   ').isEmpty());

            Assert.isNull(StashService.boxKey(null, null, null), 'no settings means the default box');
            String named = StashService.boxKey('Photos', null, null);
            Assert.areEqual(named, StashService.boxKey(' photos ', null, null), 'names ignore case and spacing');
            Assert.areNotEqual(named, StashService.boxKey('Docs', null, null));
            Assert.isNotNull(StashService.boxKey(null, 'pdf', null));
            Assert.isNotNull(StashService.boxKey(null, null, 'Type=Proof'));
            Assert.areNotEqual(StashService.boxKey(null, 'pdf', null), StashService.boxKey(null, 'png', null));

        }
    }

    private static Map<String, StashController.Check> byName(List<StashController.Check> checks) {
        Map<String, StashController.Check> out = new Map<String, StashController.Check>();
        for (StashController.Check c : checks) {
            out.put(c.name, c);
        }
        return out;
    }

    // -------------------------------------------------------------- profiles

    private static Stash_Session__c makeSession(Datetime expires) {
        Stash_Session__c s = new Stash_Session__c(
            Token__c = 'prf' + String.valueOf(Math.random()).substring(2, 12),
            Profile__c = 'Default',
            Max_Files__c = 3,
            Max_File_Size_MB__c = 5,
            Expires_At__c = expires,
            Closed__c = false
        );
        insert as system s;
        return s;
    }

    @IsTest
    static void diagnoseWithoutAProfileSkipsTheTargetCheck() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashController.debugErrors = true;
            Map<String, StashController.Check> checks = byName(StashController.diagnose(null, 'Nope_Not_Real', '001' + '000000000001' + 'AAA'));
            Assert.isFalse(checks.get('Profile').ok);
            Assert.isFalse(checks.containsKey('Target record'), 'no profile means no target check');
        }
    }

    @IsTest
    static void diagnoseSurvivesASessionWithMissingDates() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashController.debugErrors = true;
            StashService.profileOverride = accountProfile();
            Stash_Session__c s = makeSession(null);
            Map<String, StashController.Check> checks = byName(StashController.diagnose(s.Token__c, 'Default', null));
            Assert.isFalse(checks.get('Session').ok, 'a broken session is reported, not thrown');
        }
    }

    @IsTest
    static void aProfileCanLimitWhichSitesMayUseIt() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Profile__mdt p = accountProfile();
            p.Allowed_Sites__c = 'Portal, Other';
            StashService.siteOverride = 'portal';
            StashService.requireSite(p);
            StashService.siteOverride = 'elsewhere';
            try {
                StashService.requireSite(p);
                Assert.fail('a site that is not on the list must be refused');
            } catch (AuraHandledException e) {
                Assert.areEqual('Uploads are not configured for this site.', e.getMessage());
            }
        }
    }

    @IsTest
    static void recordKeyMustMatchTheSecretOnTheRecord() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Stash_Profile__mdt p = accountProfile();
            p.Record_Key_Field__c = 'AccountNumber';
            Account a = new Account(Name = 'Keyed', AccountNumber = 'secret-1');
            Account blank = new Account(Name = 'Blank');
            insert new List<Account>{ a, blank };
            Assert.areEqual(a.Id, StashService.validateTarget(a.Id, p, 'secret-1'));
            Assert.isNull(StashService.validateTarget(null, p, null), 'no record means nothing to check');
            for (List<Object> bad : new List<List<Object>>{
                new List<Object>{ a.Id, 'wrong' }, new List<Object>{ a.Id, '' },
                new List<Object>{ blank.Id, 'anything' } }) {
                try {
                    StashService.validateTarget(String.valueOf(bad[0]), p, String.valueOf(bad[1]));
                    Assert.fail('a wrong or missing key must be refused');
                } catch (AuraHandledException e) {
                    Assert.areEqual('This record cannot accept uploads.', e.getMessage());
                }
            }
            p.Record_Key_Field__c = 'NoSuchField__c';
            try {
                StashService.validateTarget(a.Id, p, 'secret-1');
                Assert.fail('a key field that does not exist must refuse');
            } catch (AuraHandledException e) {
                Assert.areEqual('This record cannot accept uploads.', e.getMessage());
            }
            try {
                StashService.validateTarget('not-an-id', p);
                Assert.fail('a bad id must be refused');
            } catch (AuraHandledException e) {
                Assert.areEqual('This record cannot accept uploads.', e.getMessage());
            }
        }
    }

    // -------------------------------------------- traces and abandoned files

    // Uploads one file, lets its session end 40 days ago, and runs the cleanup that lists it as abandoned.
    private static Id abandonedFile() {
        StashService.profileOverride = accountProfile(null);
        StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default'));
        upload(st.token, 'lost.pdf');
        Id doc = firstDocumentId(st.token);
        Stash_Session__c s = [SELECT Id FROM Stash_Session__c WHERE Token__c = :st.token WITH SYSTEM_MODE];
        s.Expires_At__c = Datetime.now().addDays(-40);
        update as system s;
        StashSessionCleanup.cleanExpired();
        return doc;
    }

    private static String result() {
        return [SELECT Retention_Result__c FROM Stash_Abandoned_Upload__c WITH SYSTEM_MODE LIMIT 1].Retention_Result__c;
    }

    @IsTest
    static void deletesAnAbandonedFileOnceItsWaitIsOver() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Id doc = abandonedFile();
            StashSessionCleanup.daysOverride = new Map<String, Integer>{ 'Default' => 60 };
            Assert.areEqual(0, StashSessionCleanup.purge(), 'not due yet');
            StashSessionCleanup.daysOverride = new Map<String, Integer>{ 'Default' => 30 };
            Assert.areEqual(1, StashSessionCleanup.purge());
            Assert.areEqual(0, [SELECT COUNT() FROM ContentDocument WHERE Id = :doc]);
            Assert.areEqual('Deleted', result());
            Assert.areEqual(0, StashSessionCleanup.purge(), 'a settled row is not looked at again');
        }
    }

    @IsTest
    static void keepsAFileThatStaffPutOnARecord() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Id doc = abandonedFile();
            Account a = new Account(Name = 'Acme');
            insert a;
            insert new ContentDocumentLink(ContentDocumentId = doc, LinkedEntityId = a.Id, ShareType = 'V');
            StashSessionCleanup.daysOverride = new Map<String, Integer>{ 'Default' => 30 };
            Assert.areEqual(0, StashSessionCleanup.purge());
            Assert.areEqual(1, [SELECT COUNT() FROM ContentDocument WHERE Id = :doc]);
            Assert.areEqual('Kept: in use', result());
        }
    }

    @IsTest
    static void notesAFileThatIsAlreadyGone() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Id doc = abandonedFile();
            delete new ContentDocument(Id = doc);
            StashSessionCleanup.daysOverride = new Map<String, Integer>{ 'Default' => 30 };
            Assert.areEqual(0, StashSessionCleanup.purge());
            Assert.areEqual('Already gone', result());
        }
    }

    @IsTest
    static void readsTheWaitingTimeFromTheProfiles() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Assert.areEqual(0, StashSessionCleanup.purge(), 'nothing is abandoned');
        }
    }

    @IsTest
    static void everyFileLeavesATraceOfWhatHappenedToIt() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account a = new Account(Name = 'Acme');
            insert a;
            StashService.profileOverride = accountProfile(null);
            StashController.SessionState st = StashController.createSession(new StashController.SessionRequest('Default').record(a.Id));
            upload(st.token, 'one.pdf');
            StashController.removeFile(st.token, firstDocumentId(st.token));
            Stash_Abandoned_Upload__c gone = [
                SELECT File_Name__c, Retention_Result__c, Target_Record_Id__c, Uploaded_By__c FROM Stash_Abandoned_Upload__c WITH SYSTEM_MODE
            ];
            Assert.areEqual('Removed by uploader', gone.Retention_Result__c);
            Assert.isNull(gone.File_Name__c, 'a removed file leaves no name behind');
            Assert.areEqual(String.valueOf(a.Id), gone.Target_Record_Id__c);
            Assert.areEqual(UserInfo.getUserId(), gone.Uploaded_By__c);

            upload(st.token, 'two.pdf');
            StashController.finalizeAndClose(st.token);
            Stash_Session__c s = [SELECT Id FROM Stash_Session__c WHERE Token__c = :st.token WITH SYSTEM_MODE];
            s.Expires_At__c = Datetime.now().addDays(-3);
            update as system s;
            StashSessionCleanup.cleanExpired();
            Assert.areEqual(UserInfo.getUserId(), [SELECT Uploaded_By__c FROM Stash_Upload_History__c WITH SYSTEM_MODE].Uploaded_By__c);
        }
    }

    // ------------------------------------------------------------ field list

    @IsTest
    static void listsFieldsOfAKnownObject() {
        Test.startTest();
        List<StashService.Field> fields = StashService.getObjectFields('ContentVersion');
        Test.stopTest();
        Assert.isNotNull(fields, 'ContentVersion should be found');
        Boolean sawLookup = false;
        for (StashService.Field f : fields) {
            Assert.isNotNull(f.name, 'Every field has a name');
            if (f.parentObjectName != null) {
                sawLookup = true;
            }
        }
        Assert.isTrue(sawLookup, 'ContentVersion has at least one lookup');
    }

    @IsTest
    static void unknownObjectReturnsNull() {
        Assert.isNull(StashService.getObjectFields('Not_An_Object__c'), 'Unknown object gives null');
    }
}

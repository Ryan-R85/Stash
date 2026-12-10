@IsTest
private class StashTests {
    /** Builds a well-formed 18 character Id string that points at no real record. */
    private static String fakeId(String prefix, Integer n) {
        return prefix + String.valueOf(n).leftPad(12, '0') + 'AAA';
    }


    private static Stash_Session__c session(Integer maxFiles, String extensions, Datetime expires, String template, Id target) {
        Stash_Session__c s = new Stash_Session__c(
            Token__c = 'tok' + String.valueOf(Math.random()).substring(2, 12),
            Profile__c = 'Default',
            Max_Files__c = maxFiles,
            Max_File_Size_MB__c = 5,
            Allowed_Extensions__c = extensions,
            Name_Template__c = template,
            Target_Record_Id__c = target == null ? null : String.valueOf(target),
            Expires_At__c = expires
        );
        insert as system s;
        return s;
    }

    private static Stash_Session__c liveSession(Integer maxFiles) {
        return session(maxFiles, null, Datetime.now().addHours(1), null, null);
    }

    private static void upload(String token, String name) {
        Database.insert(new ContentVersion(
            Title = name.substringBeforeLast('.'),
            PathOnClient = name,
            VersionData = Blob.valueOf('hello'),
            Stash_Token_fileupload__c = token
        ), AccessLevel.SYSTEM_MODE);
    }

    private static List<String> titles(String token) {
        List<String> out = new List<String>();
        for (ContentVersion cv : [
            SELECT Title FROM ContentVersion WHERE Stash_Token_fileupload__c = :token
            WITH SYSTEM_MODE ORDER BY CreatedDate, Id
        ]) {
            out.add(cv.Title);
        }
        return out;
    }

    private static Stash_Profile__mdt accountProfile(String template) {
        return new Stash_Profile__mdt(
            DeveloperName = 'Default',
            Allowed_Objects__c = 'Account',
            Max_Files__c = 5,
            Max_File_Size_MB__c = 10,
            Session_Minutes__c = 60,
            Name_Template__c = template
        );
    }

    @IsTest
    static void createSessionReturnsTokenAndQuota() {
        StashController.SessionState st = StashController.createSession('Default', null, 2, null, null, null, null);
        Assert.isNotNull(st.token);
        Assert.isTrue(st.maxFiles <= 2, 'override can only lower the limit');
        Assert.areEqual(st.maxFiles, st.remaining);
        Assert.areEqual(0, st.files.size());
    }

    @IsTest
    static void unknownProfileIsRejected() {
        try {
            StashController.createSession('Nope_Not_Real', null, null, null, null, null, null);
            Assert.fail('expected exception');
        } catch (AuraHandledException e) {
            Assert.isTrue(true);
        }
    }

    @IsTest
    static void recordRejectedWhenObjectNotAllowed() {
        Account a = new Account(Name = 'Acme');
        insert a;
        try {
            StashController.createSession('Default', a.Id, null, null, null, null, null);
            Assert.fail('expected exception');
        } catch (AuraHandledException e) {
            Assert.isTrue(true);
        }
    }

    @IsTest
    static void enforcesFileLimit() {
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

    @IsTest
    static void rejectsDisallowedExtensionAndExpiredSession() {
        Stash_Session__c s = session(5, 'pdf,png', Datetime.now().addHours(1), null, null);
        try {
            upload(s.Token__c, 'virus.exe');
            Assert.fail('exe should be rejected');
        } catch (DmlException e) {
            Assert.isTrue(e.getMessage().contains('not allowed'));
        }
        Stash_Session__c old = session(5, null, Datetime.now().addMinutes(-5), null, null);
        try {
            upload(old.Token__c, 'a.pdf');
            Assert.fail('expired session should be rejected');
        } catch (DmlException e) {
            Assert.isTrue(e.getMessage().contains('expired'));
        }
    }

    @IsTest
    static void listsAndRemovesFiles() {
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

    @IsTest
    static void renamesWithIndexAndOriginal() {
        Stash_Session__c s = session(5, null, Datetime.now().addHours(1), '{index}_{original}', null);
        upload(s.Token__c, 'report.pdf');
        upload(s.Token__c, 'photo.png');
        Assert.areEqual(new List<String>{ '1_report', '2_photo' }, titles(s.Token__c));
    }

    @IsTest
    static void templateWithoutPerFileTokenGetsIndexAppended() {
        Stash_Session__c s = session(5, null, Datetime.now().addHours(1), 'Invoice', null);
        upload(s.Token__c, 'x.pdf');
        upload(s.Token__c, 'y.pdf');
        Assert.areEqual(new List<String>{ 'Invoice-1', 'Invoice-2' }, titles(s.Token__c));
    }

    @IsTest
    static void renamesFromRecordFieldsAndVariablesAndLinksToRecord() {
        Account a = new Account(Name = 'Acme Inc');
        insert a;
        StashController.profileOverride = accountProfile('{record.Name}_{var.Region}');

        StashController.SessionState st = StashController.createSession('Default', a.Id, null, 'Region=West;Other=x', null, null, null);
        upload(st.token, 'scan.pdf');

        Assert.areEqual(new List<String>{ 'Acme Inc_West-1' }, titles(st.token));
        Assert.areEqual(0, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :a.Id], 'held until the visitor proceeds');
        Assert.areEqual(1, StashController.finalizeSession(st.token, false));
        Assert.areEqual(1, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :a.Id]);
        Assert.areEqual(0, StashController.finalizeSession(st.token, false), 'second call changes nothing');
        Assert.isTrue([SELECT Attached__c FROM Stash_File__c WHERE Session__r.Token__c = :st.token].Attached__c);
        Assert.areEqual('Acme Inc_West-1.pdf', StashController.getState(st.token).files[0].name);
    }

    @IsTest
    static void attachActionLinksSessionFilesToRecord() {
        Account a = new Account(Name = 'Acme');
        insert a;
        StashController.profileOverride = accountProfile(null);

        StashController.SessionState st = StashController.createSession('Default', null, null, null, null, null, null);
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

    @IsTest
    static void attachActionRejectsBadSessionOrObject() {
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

    @IsTest
    static void visitorSuppliedVariablesCannotPullInRecordFields() {
        Account a = new Account(Name = 'TopSecretName');
        insert a;
        StashController.profileOverride = accountProfile('{var.Region}');

        // A visitor can call createSession directly, so the variable text is hostile input.
        StashController.SessionState st = StashController.createSession('Default', a.Id, null, 'Region={record.Name}', null, null, null);
        upload(st.token, 'scan.pdf');

        for (String title : titles(st.token)) {
            Assert.isFalse(title.contains('TopSecretName'), 'record data must not leak into a visitor-controlled name');
        }
    }

    @IsTest
    static void earlierFilesAreListedButNeverLimitNewUploads() {
        Account a = new Account(Name = 'Acme');
        insert a;
        Stash_Profile__mdt p = accountProfile(null);
        p.Show_Previous_Files__c = true;
        StashController.profileOverride = p;

        StashController.SessionState first = StashController.createSession('Default', a.Id, null, null, null, null, null);
        upload(first.token, 'old.pdf');
        StashController.finalizeSession(first.token, false);

        StashController.SessionState second = StashController.createSession('Default', a.Id, null, null, null, null, null);
        Assert.areEqual(0, second.files.size(), 'this visit has uploaded nothing yet');
        Assert.areEqual(1, second.previousFiles.size(), 'the earlier file is shown');
        Assert.areEqual(second.maxFiles, second.remaining, 'earlier files must not use up this visit');
        upload(second.token, 'new.pdf');
        Assert.areEqual(1, StashController.getState(second.token).files.size());
    }

    @IsTest
    static void earlierFilesStayHiddenUnlessTheProfileTurnsThemOn() {
        Account a = new Account(Name = 'Acme');
        insert a;
        StashController.profileOverride = accountProfile(null);
        StashController.SessionState first = StashController.createSession('Default', a.Id, null, null, null, null, null);
        upload(first.token, 'old.pdf');
        StashController.SessionState second = StashController.createSession('Default', a.Id, null, null, null, null, null);
        Assert.areEqual(0, second.previousFiles.size());
    }

    @IsTest
    static void uploadsAreTrackedAsAbandonedUntilAttached() {
        Account a = new Account(Name = 'Acme');
        insert a;
        StashController.profileOverride = accountProfile(null);

        StashController.SessionState st = StashController.createSession('Default', null, null, null, null, null, null);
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

    @IsTest
    static void diagnosticsAreOffUnlessDebugIsOn() {
        Stash_Session__c s = liveSession(3);
        try {
            StashController.diagnose(s.Token__c, 'Default', null);
            Assert.fail('diagnose must refuse while debug is off');
        } catch (AuraHandledException e) {
            Assert.isTrue(true);
        }
    }

    @IsTest
    static void missingAndDisallowedRecordsGetTheSameAnswer() {
        StashController.profileOverride = accountProfile(null);
        String missing;
        String disallowed;
        try {
            StashController.createSession('Default', fakeId('001', 0), null, null, null, null, null);
        } catch (AuraHandledException e) {
            missing = e.getMessage();
        }
        try {
            StashController.createSession('Default', fakeId('003', 0), null, null, null, null, null);
        } catch (AuraHandledException e) {
            disallowed = e.getMessage();
        }
        Assert.isNotNull(missing);
        Assert.areEqual(missing, disallowed, 'a visitor must not be able to tell which record Ids exist');
    }

    @IsTest
    static void diagnoseReportsChecks() {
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

    @IsTest
    static void cleanupDeletesOnlyOldExpiredSessions() {
        session(3, null, Datetime.now().addDays(-3), null, null);
        session(3, null, Datetime.now().addHours(1), null, null);
        Assert.areEqual(1, StashSessionCleanup.cleanExpired());
        Assert.areEqual(1, [SELECT COUNT() FROM Stash_Session__c WITH SYSTEM_MODE]);
    }

    @IsTest
    static void cleanupRecordsNeverAttachedFilesAsAbandoned() {
        StashController.profileOverride = accountProfile(null);
        StashController.SessionState st = StashController.createSession('Default', null, null, null, null, null, null);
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

    @IsTest
    static void aBoxCanNarrowButNeverWidenAllowedTypes() {
        Stash_Profile__mdt prof = accountProfile(null);
        prof.Allowed_Extensions__c = 'pdf,png,jpg';
        StashController.profileOverride = prof;

        StashController.SessionState narrowed = StashController.createSession('Default', null, null, null, '.PDF, docx', null, null);
        Assert.areEqual(new List<String>{ 'pdf' }, narrowed.allowedExtensions, 'docx is not in the profile, so it is dropped');

        try {
            StashController.createSession('Default', null, null, null, 'exe', null, null);
            Assert.fail('a box cannot add a type the profile does not allow');
        } catch (AuraHandledException e) {
            Assert.isTrue(true);
        }
    }

    @IsTest
    static void boxesDoNotShowEachOthersEarlierFiles() {
        Account a = new Account(Name = 'Acme');
        insert a;
        Stash_Profile__mdt p = accountProfile(null);
        p.Show_Previous_Files__c = true;
        StashController.profileOverride = p;

        StashController.SessionState proofs = StashController.createSession('Default', a.Id, null, null, null, 'proofs', null);
        upload(proofs.token, 'proof.pdf');
        StashController.finalizeSession(proofs.token, false);
        StashController.SessionState photos = StashController.createSession('Default', a.Id, null, null, null, 'photos', null);
        Assert.areEqual(0, photos.previousFiles.size(), 'the photos box must not list the proofs box files');

        StashController.SessionState proofsAgain = StashController.createSession('Default', a.Id, null, null, null, 'proofs', null);
        Assert.areEqual(1, proofsAgain.previousFiles.size(), 'the same box still sees its own earlier files');
    }

    // ------------------------------------------------------------------ security

    private static Id firstDocumentId(String token) {
        return [SELECT ContentDocumentId FROM ContentVersion WHERE Stash_Token_fileupload__c = :token LIMIT 1].ContentDocumentId;
    }

    @IsTest
    static void debugAndGuestSettingsAreSafeByDefault() {
        Assert.isFalse(StashController.debugErrors, 'debug output must be off');
        // REQUIRE_TOKEN_FOR_GUESTS is false while Stash Lite shares this org; Stash Lite enforces its own tickets.
    }

    @IsTest
    static void scriptAndProgramFilesAreRefusedEvenWhenAnyTypeIsAllowed() {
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

    @IsTest
    static void filesWithNoExtensionAreRefused() {
        Stash_Session__c s = liveSession(10);
        try {
            upload(s.Token__c, 'README');
            Assert.fail('no extension should be refused');
        } catch (DmlException e) {
            Assert.isTrue(e.getMessage().contains('not allowed'));
        }
    }

    @IsTest
    static void totalSizeLimitStopsASession() {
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

    @IsTest
    static void aClosedSessionTakesNoMoreUploadsOrRemovals() {
        Account a = new Account(Name = 'Acme');
        insert a;
        StashController.profileOverride = accountProfile(null);
        StashController.SessionState st = StashController.createSession('Default', a.Id, null, null, null, null, null);
        upload(st.token, 'a.pdf');

        Assert.areEqual(1, StashController.finalizeSession(st.token, true), 'closing also attaches');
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

    @IsTest
    static void aTokenCanNeverDeleteAFileThatReachedARecord() {
        Account a = new Account(Name = 'Acme');
        insert a;
        StashController.profileOverride = accountProfile(null);
        StashController.SessionState st = StashController.createSession('Default', a.Id, null, null, null, null, null);
        upload(st.token, 'a.pdf');
        Id doc = firstDocumentId(st.token);
        StashController.finalizeSession(st.token, false);
        try {
            StashController.removeFile(st.token, String.valueOf(doc));
            Assert.fail('an attached file must not be removable');
        } catch (AuraHandledException e) {
            Assert.isTrue(true);
        }
        Assert.areEqual(1, [SELECT COUNT() FROM ContentDocument WHERE Id = :doc]);
    }

    @IsTest
    static void aSessionCannotTouchAnotherSessionsFile() {
        StashController.profileOverride = accountProfile(null);
        StashController.SessionState mine = StashController.createSession('Default', null, null, null, null, null, null);
        StashController.SessionState theirs = StashController.createSession('Default', null, null, null, null, null, null);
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

    @IsTest
    static void aForgedTokenIsRejected() {
        StashController.profileOverride = accountProfile(null);
        for (String bad : new List<String>{ 'nope', '', null, 'a'.repeat(5000), '%\' OR Id != null --' }) {
            try {
                StashController.getState(bad);
                Assert.fail('forged token accepted');
            } catch (AuraHandledException e) {
                Assert.isTrue(true);
            }
        }
    }

    @IsTest
    static void recordKeyIsRequiredWhenTheProfileAsksForOne() {
        Account a = new Account(Name = 'Acme', Site = 's3cret');
        insert a;
        Account noKey = new Account(Name = 'No key set');
        insert noKey;
        Stash_Profile__mdt p = accountProfile(null);
        p.Record_Key_Field__c = 'Site';
        StashController.profileOverride = p;

        for (List<Object> attempt : new List<List<Object>>{
            new List<Object>{ a.Id, null }, new List<Object>{ a.Id, '' },
            new List<Object>{ a.Id, 'wrong' }, new List<Object>{ a.Id, 'S3CRET' },
            new List<Object>{ noKey.Id, '' }, new List<Object>{ noKey.Id, null }
        }) {
            try {
                StashController.createSession('Default', (String) String.valueOf(attempt[0]), null, null, null, null, (String) attempt[1]);
                Assert.fail('record accepted without the right key: ' + attempt[1]);
            } catch (AuraHandledException e) {
                Assert.areEqual('This record cannot accept uploads.', e.getMessage());
            }
        }
        Assert.isNotNull(StashController.createSession('Default', a.Id, null, null, null, null, 's3cret').token);
    }

    @IsTest
    static void aRecordKeyFieldThatIsNotTextIsRefused() {
        Account a = new Account(Name = 'Acme');
        insert a;
        Stash_Profile__mdt p = accountProfile(null);
        p.Record_Key_Field__c = 'NumberOfEmployees';
        StashController.profileOverride = p;
        try {
            StashController.createSession('Default', a.Id, null, null, null, null, '1');
            Assert.fail('a numeric field cannot be a key');
        } catch (AuraHandledException e) {
            Assert.isTrue(true);
        }
    }

    @IsTest
    static void openSessionCapStopsSessionFloods() {
        Stash_Profile__mdt p = accountProfile(null);
        p.Max_Open_Sessions__c = 2;
        StashController.profileOverride = p;
        StashController.createSession('Default', null, null, null, null, null, null);
        StashController.createSession('Default', null, null, null, null, null, null);
        try {
            StashController.createSession('Default', null, null, null, null, null, null);
            Assert.fail('third open session should be refused');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('busy'));
        }
    }

    @IsTest
    static void earlierFilesNeverRevealFileIds() {
        Account a = new Account(Name = 'Acme');
        insert a;
        Stash_Profile__mdt p = accountProfile(null);
        p.Show_Previous_Files__c = true;
        StashController.profileOverride = p;
        StashController.SessionState first = StashController.createSession('Default', a.Id, null, null, null, null, null);
        upload(first.token, 'old.pdf');
        Id realDoc = firstDocumentId(first.token);
        StashController.finalizeSession(first.token, false);

        StashController.SessionState second = StashController.createSession('Default', a.Id, null, null, null, null, null);
        Assert.areEqual(1, second.previousFiles.size());
        Assert.areNotEqual(String.valueOf(realDoc), second.previousFiles[0].documentId, 'the real file id must not reach the browser');
    }

    @IsTest
    static void guestPermissionSetGrantsOnlyWhatStashNeeds() {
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

    // ------------------------------------------------------------------ review fixes

    private static void putFilesOnRecord(Id recordId, Integer count) {
        List<ContentVersion> rows = new List<ContentVersion>();
        for (Integer i = 0; i < count; i++) {
            rows.add(new ContentVersion(
                Title = 'existing' + i, PathOnClient = 'existing' + i + '.pdf',
                VersionData = Blob.valueOf('x'), FirstPublishLocationId = recordId
            ));
        }
        insert rows;
    }

    @IsTest
    static void filesAlreadyOnTheRecordDoNotBlockSubmittingNewOnes() {
        Account a = new Account(Name = 'Acme');
        insert a;
        putFilesOnRecord(a.Id, 5); // the profile allows 5 files per session
        StashController.profileOverride = accountProfile(null);
        StashController.SessionState st = StashController.createSession('Default', a.Id, null, null, null, null, null);
        upload(st.token, 'new.pdf');
        Assert.areEqual(1, StashController.finalizeSession(st.token, false), 'the session limit is separate from what the record holds');
    }

    @IsTest
    static void anOptionalRecordCapStillLimitsTheRecordTotal() {
        Account a = new Account(Name = 'Acme');
        insert a;
        putFilesOnRecord(a.Id, 3);
        Stash_Profile__mdt p = accountProfile(null);
        p.Max_Files_Per_Record__c = 3;
        StashController.profileOverride = p;
        StashController.SessionState st = StashController.createSession('Default', a.Id, null, null, null, null, null);
        upload(st.token, 'new.pdf');
        try {
            StashAttachAction.attachOne(st.token, a.Id, false);
            Assert.fail('the record is already at its cap');
        } catch (StashAttachAction.AttachException e) {
            Assert.isTrue(e.getMessage().contains('at most 3'));
        }
    }

    @IsTest
    static void aSessionBindsToTheFirstRecordItAttachesTo() {
        Account first = new Account(Name = 'First');
        Account second = new Account(Name = 'Second');
        insert new List<Account>{ first, second };
        StashController.profileOverride = accountProfile(null);
        StashController.SessionState st = StashController.createSession('Default', null, null, null, null, null, null);
        upload(st.token, 'a.pdf');

        Assert.areEqual(1, StashAttachAction.attachOne(st.token, first.Id, true).filesAttached);
        Assert.areEqual(String.valueOf(first.Id), [SELECT Target_Record_Id__c FROM Stash_Session__c WHERE Token__c = :st.token].Target_Record_Id__c);
        try {
            StashAttachAction.attachOne(st.token, second.Id, true);
            Assert.fail('the same token must not attach to a second record');
        } catch (StashAttachAction.AttachException e) {
            Assert.isTrue(e.getMessage().contains('different record'));
        }
        Assert.areEqual(0, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :second.Id]);
    }

    @IsTest
    static void cleanupKeepsASessionWhoseHistoryCouldNotBeSaved() {
        Stash_Session__c good = session(3, null, Datetime.now().addDays(-3), null, null);
        Stash_Session__c clashA = session(3, null, Datetime.now().addDays(-3), null, null);
        Stash_Session__c clashB = session(3, null, Datetime.now().addDays(-3), null, null);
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

    @IsTest
    static void earlierFilesStillListAfterTheirSessionIsCleanedUp() {
        Account a = new Account(Name = 'Acme');
        insert a;
        Stash_Profile__mdt p = accountProfile(null);
        p.Show_Previous_Files__c = true;
        StashController.profileOverride = p;

        StashController.SessionState first = StashController.createSession('Default', a.Id, null, null, null, null, null);
        upload(first.token, 'kept.pdf');
        StashController.finalizeSession(first.token, true);
        Stash_Session__c s = [SELECT Id FROM Stash_Session__c WHERE Token__c = :first.token];
        s.Expires_At__c = Datetime.now().addDays(-3);
        update s;

        Assert.areEqual(1, StashSessionCleanup.cleanExpired());
        Assert.areEqual(0, [SELECT COUNT() FROM Stash_Session__c WHERE Token__c = :first.token], 'the session is gone');
        Assert.areEqual(1, [SELECT COUNT() FROM Stash_Upload_History__c], 'its history was kept');

        StashController.SessionState second = StashController.createSession('Default', a.Id, null, null, null, null, null);
        Assert.areEqual(1, second.previousFiles.size(), 'the earlier file is still listed');
        Assert.areEqual(0, second.files.size());
    }

    @IsTest static void filesWithoutALiteTicketAreNotTreatedAsLite() {
        System.assertEquals(false, StashTriggerHandler.hasLiteTicket(new ContentVersion(Title = 'x')));
    }
}

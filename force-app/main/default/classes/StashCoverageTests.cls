/**
 * Extra tests that cover error paths and edge cases in StashController.
 * The main behaviour and security tests are in StashTests.
 */
@IsTest
private class StashCoverageTests {
    // Builds a well-formed 18 character Id string that points at no real record.
    private static String fakeId(String prefix, Integer n) {
        return prefix + String.valueOf(n).leftPad(12, '0') + 'AAA';
    }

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

    private static void upload(String token, String name) {
        Database.insert(new ContentVersion(
            Title = name.substringBeforeLast('.'),
            PathOnClient = name,
            VersionData = Blob.valueOf('hello'),
            Stash_Token_fileupload__c = token
        ), AccessLevel.SYSTEM_MODE);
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
            StashProfiles.profileOverride = p;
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
            StashProfiles.profileOverride = accountProfile();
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
            Assert.areEqual(new List<String>{ 'pdf', 'png' }, StashUtil.parseList(' .PDF, ,png,'));
            Assert.isTrue(StashUtil.parseList(null).isEmpty());
            Assert.isTrue(StashUtil.parseList('   ').isEmpty());

            Assert.isNull(StashSessions.boxKey(null, null, null), 'no settings means the default box');
            String named = StashSessions.boxKey('Photos', null, null);
            Assert.areEqual(named, StashSessions.boxKey(' photos ', null, null), 'names ignore case and spacing');
            Assert.areNotEqual(named, StashSessions.boxKey('Docs', null, null));
            Assert.isNotNull(StashSessions.boxKey(null, 'pdf', null));
            Assert.isNotNull(StashSessions.boxKey(null, null, 'Type=Proof'));
            Assert.areNotEqual(StashSessions.boxKey(null, 'pdf', null), StashSessions.boxKey(null, 'png', null));

        }
    }

    private static Map<String, StashController.Check> byName(List<StashController.Check> checks) {
        Map<String, StashController.Check> out = new Map<String, StashController.Check>();
        for (StashController.Check c : checks) {
            out.put(c.name, c);
        }
        return out;
    }
}

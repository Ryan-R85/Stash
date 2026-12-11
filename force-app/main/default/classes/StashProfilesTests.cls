@IsTest
private class StashProfilesTests {

    private static Stash_Profile__mdt accountProfile() {
        return new Stash_Profile__mdt(
            DeveloperName = 'Default',
            Allowed_Objects__c = 'Account',
            Max_Files__c = 5,
            Max_File_Size_MB__c = 10,
            Session_Minutes__c = 60
        );
    }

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

    private static Map<String, StashController.Check> byName(List<StashController.Check> checks) {
        Map<String, StashController.Check> out = new Map<String, StashController.Check>();
        for (StashController.Check c : checks) {
            out.put(c.name, c);
        }
        return out;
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
            StashProfiles.profileOverride = accountProfile();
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
            StashProfiles.siteOverride = 'portal';
            StashProfiles.requireSite(p);
            StashProfiles.siteOverride = 'elsewhere';
            try {
                StashProfiles.requireSite(p);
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
            Assert.areEqual(a.Id, StashProfiles.validateTarget(a.Id, p, 'secret-1'));
            Assert.isNull(StashProfiles.validateTarget(null, p, null), 'no record means nothing to check');
            for (List<Object> bad : new List<List<Object>>{
                new List<Object>{ a.Id, 'wrong' }, new List<Object>{ a.Id, '' },
                new List<Object>{ blank.Id, 'anything' } }) {
                try {
                    StashProfiles.validateTarget(String.valueOf(bad[0]), p, String.valueOf(bad[1]));
                    Assert.fail('a wrong or missing key must be refused');
                } catch (AuraHandledException e) {
                    Assert.areEqual('This record cannot accept uploads.', e.getMessage());
                }
            }
            p.Record_Key_Field__c = 'NoSuchField__c';
            try {
                StashProfiles.validateTarget(a.Id, p, 'secret-1');
                Assert.fail('a key field that does not exist must refuse');
            } catch (AuraHandledException e) {
                Assert.areEqual('This record cannot accept uploads.', e.getMessage());
            }
            try {
                StashProfiles.validateTarget('not-an-id', p);
                Assert.fail('a bad id must be refused');
            } catch (AuraHandledException e) {
                Assert.areEqual('This record cannot accept uploads.', e.getMessage());
            }
        }
    }
}

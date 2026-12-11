@IsTest
private class StashInstallTests {
    @IsTest static void installSchedulesTheCleanupJobOnce() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashInstall.jobName = 'Stash install test job';
            Test.startTest();
            Test.testInstall(new StashInstall(), null);
            Test.testInstall(new StashInstall(), new Version(1, 0), true);
            Test.stopTest();
            System.assertEquals(1, [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = :StashInstall.jobName]);

        }
    }

    @IsTest static void aBadScheduleNeverFailsTheInstall() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            StashInstall.jobName = 'Stash install test job';
            StashInstall.schedule = 'not a schedule';
            Test.startTest();
            Test.testInstall(new StashInstall(), null);
            Test.stopTest();
            System.assertEquals(0, [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = :StashInstall.jobName], 'no job was made');
        }
    }
}

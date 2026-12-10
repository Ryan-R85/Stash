@IsTest
private class StashInstallTests {
    @IsTest static void installSchedulesTheCleanupJobOnce() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Test.startTest();
            Test.testInstall(new StashInstall(), null);
            Test.testInstall(new StashInstall(), new Version(1, 0), true);
            Test.stopTest();
            System.assertEquals(1, [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = :StashInstall.JOB_NAME]);

        }
    }
}

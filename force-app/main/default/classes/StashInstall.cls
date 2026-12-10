/** Runs after Stash is installed or upgraded as a package: schedules the nightly cleanup job once. */
global class StashInstall implements InstallHandler {

    @TestVisible private static final String JOB_NAME = 'Stash session cleanup';

    global void onInstall(InstallContext context) {
        scheduleCleanup();
    }

    @TestVisible
    private static void scheduleCleanup() {
        try {
            if ([SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = :JOB_NAME] == 0) {
                System.schedule(JOB_NAME, '0 0 3 * * ?', new StashSessionCleanup());
            }
        } catch (Exception e) {
            // Never fail an install over the job. An admin can schedule StashSessionCleanup in Setup.
            System.debug(LoggingLevel.WARN, 'Stash cleanup job not scheduled: ' + e.getMessage());
        }
    }
}

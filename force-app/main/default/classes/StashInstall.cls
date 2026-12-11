/** Runs after Stash is installed or upgraded as a package: schedules the nightly cleanup job once. */
global class StashInstall implements InstallHandler { // NOPMD - InstallHandler requires global

    @TestVisible private static String jobName = 'Stash session cleanup';
    @TestVisible private static String schedule = '0 0 3 * * ?';

    /**
     * Called by Salesforce after install or upgrade.
     * @param context The install details (unused).
     */
    global void onInstall(InstallContext context) {
        scheduleCleanup();
    }

    @TestVisible
    private static void scheduleCleanup() {
        try {
            if ([SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = :jobName] == 0) {
                System.schedule(jobName, schedule, new StashSessionCleanup());
            }
        } catch (Exception e) {
            // Never fail an install over the job. An admin can schedule StashSessionCleanup in Setup.
            System.debug(LoggingLevel.WARN, 'Stash cleanup job not scheduled: ' + e.getMessage()); // NOPMD - install must not fail
        }
    }
}

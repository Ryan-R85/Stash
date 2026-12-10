/** The limits Stash applies when a session starts: request size, open-session cap, file cap and file types. */
public without sharing class StashLimits {

    private static final Integer DEFAULT_MAX_FILES = 20;
    private static final Integer DEFAULT_MAX_OPEN_SESSIONS = 100;
    private static final String INVALID = 'Invalid request.';

    /**
     * Refuses oversized values from the browser.
     * @param r The request.
     */
    public static void checkRequestSize(StashController.SessionRequest r) {
        if ((r.variables != null && r.variables.length() > 2000)
            || (r.boxId != null && r.boxId.length() > 200)
            || (r.recordKey != null && r.recordKey.length() > 255)) {
            throw StashUtil.fail(INVALID);
        }
    }

    /**
     * Cap on open sessions: bots cannot pile up unlimited sessions and fill the org.
     * @param p The profile.
     */
    public static void checkOpenSessions(Stash_Profile__mdt p) {
        Integer openCap = p.Max_Open_Sessions__c != null ? Integer.valueOf(p.Max_Open_Sessions__c) : DEFAULT_MAX_OPEN_SESSIONS;
        Datetime rightNow = Datetime.now();
        Integer open = [
            SELECT COUNT() FROM Stash_Session__c
            WHERE Profile__c = :p.DeveloperName AND Expires_At__c > :rightNow AND Closed__c = false
            WITH SYSTEM_MODE
        ];
        if (open >= openCap) {
            throw StashUtil.fail('Uploads are busy right now. Please try again in a few minutes.');
        }
    }

    /**
     * The file cap for a session. A page-level cap can only LOWER the profile's limit.
     * @param p The profile.
     * @param maxFilesOverride The page's cap, may be null.
     * @return The cap to use.
     */
    public static Integer maxFilesFor(Stash_Profile__mdt p, Integer maxFilesOverride) {
        Integer maxFiles = p.Max_Files__c != null ? Integer.valueOf(p.Max_Files__c) : DEFAULT_MAX_FILES;
        if (maxFilesOverride != null && maxFilesOverride > 0 && maxFilesOverride < maxFiles) {
            return maxFilesOverride;
        }
        return maxFiles;
    }

    /**
     * The file types for a session. A box may only narrow what the profile allows, never widen it.
     * @param p The profile.
     * @param extensionsOverride The box's types, may be blank.
     * @return The types to allow.
     */
    public static String narrowedExtensions(Stash_Profile__mdt p, String extensionsOverride) {
        if (String.isBlank(extensionsOverride)) {
            return p.Allowed_Extensions__c;
        }
        if (extensionsOverride.length() > 500) {
            throw StashUtil.fail(INVALID);
        }
        List<String> profileList = StashUtil.parseList(p.Allowed_Extensions__c);
        List<String> kept = new List<String>();
        for (String ext : StashUtil.parseList(extensionsOverride.replace('.', ''))) {
            if (profileList.isEmpty() || profileList.contains(ext)) {
                kept.add(ext);
            }
        }
        if (kept.isEmpty()) {
            throw StashUtil.fail(INVALID);
        }
        return String.join(kept, ',');
    }
}

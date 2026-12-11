/**
 * Finds the Stash Profile for a request and checks the target record against it. Runs without sharing,
 * because guests have no access to custom metadata or to the target records.
 */
public without sharing class StashProfiles {

    private static final String CANNOT_ACCEPT = 'This record cannot accept uploads.';

    @TestVisible private static Stash_Profile__mdt profileOverride;
    @TestVisible private static String siteOverride;

    /**
     * Loads one profile by its DeveloperName.
     * @param developerName The profile name.
     * @return The profile, or null when there is none.
     */
    public static Stash_Profile__mdt loadProfile(String developerName) {
        if (profileOverride != null) {
            return profileOverride;
        }
        List<Stash_Profile__mdt> rows = [
            SELECT DeveloperName, Max_Files__c, Max_File_Size_MB__c, Allowed_Extensions__c,
                   Allowed_Objects__c, Allowed_Sites__c, Show_Previous_Files__c, Name_Template__c, Session_Minutes__c,
                   Max_Total_MB__c, Max_Open_Sessions__c, Record_Key_Field__c, Max_Files_Per_Record__c
            FROM Stash_Profile__mdt
            WHERE DeveloperName = :developerName
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    /**
     * Picks the profile for a request: the one asked for, else the site's own, else Default.
     * @param requested The requested profile name, may be blank.
     * @return The profile.
     */
    public static Stash_Profile__mdt findProfile(String requested) {
        if (profileOverride != null) {
            return profileOverride;
        }
        List<String> names = new List<String>();
        if (String.isNotBlank(requested)) {
            names.add(requested.trim());
        } else {
            String siteName = Site.getName();
            if (String.isNotBlank(siteName)) {
                names.add(siteName);
            }
            names.add('Default');
        }
        for (String n : names) {
            Stash_Profile__mdt p = loadProfile(n);
            if (p != null) {
                return p;
            }
        }
        throw StashUtil.fail('Uploads are not configured for this site.');
    }

    /**
     * The browser chooses which profile to ask for, so a profile can limit where it may be used.
     * Allowed_Sites__c is a comma list of site API names. Blank means any site.
     * Signed-in users in Lightning (no site) are not affected.
     * @param p The profile.
     */
    public static void requireSite(Stash_Profile__mdt p) {
        List<String> sites = StashUtil.parseList(p.Allowed_Sites__c);
        String current = siteOverride == null ? Site.getName() : siteOverride;
        if (!sites.isEmpty() && current != null && !sites.contains(current.toLowerCase())) {
            throw StashUtil.fail('Uploads are not configured for this site.');
        }
    }

    /**
     * Object and existence checks, then the record key when the profile requires one.
     * @param recordId The record id as text, may be blank.
     * @param p The profile.
     * @param recordKey The secret the visitor supplied for the record.
     * @return The record id, or null when none was given.
     */
    public static Id validateTarget(String recordId, Stash_Profile__mdt p, String recordKey) {
        Id targetId = validateTarget(recordId, p);
        if (targetId != null && String.isNotBlank(p.Record_Key_Field__c)) {
            checkRecordKey(targetId, p.Record_Key_Field__c.trim().toLowerCase(), recordKey);
        }
        return targetId;
    }

    private static void checkRecordKey(Id targetId, String field, String recordKey) {
        Schema.DescribeSObjectResult describe = targetId.getSObjectType().getDescribe();
        Schema.SObjectField f = describe.fields.getMap().get(field);
        if (f == null || f.getDescribe().getType() != Schema.DisplayType.STRING || String.isBlank(recordKey)) {
            throw StashUtil.fail(CANNOT_ACCEPT);
        }
        List<SObject> rows = Database.queryWithBinds(
            'SELECT ' + field + ' FROM ' + describe.getName() + ' WHERE Id = :rid LIMIT 1',
            new Map<String, Object>{ 'rid' => targetId },
            AccessLevel.SYSTEM_MODE
        );
        String actual = rows.isEmpty() ? null : (String) rows[0].get(field);
        // A blank key on the record never matches, so a missing key cannot open the door.
        if (String.isBlank(actual) || !actual.equals(recordKey)) {
            throw StashUtil.fail(CANNOT_ACCEPT);
        }
    }

    /**
     * Object and existence checks.
     * @param recordId The record id as text, may be blank.
     * @param p The profile.
     * @return The record id, or null when none was given.
     */
    public static Id validateTarget(String recordId, Stash_Profile__mdt p) {
        if (String.isBlank(recordId)) {
            return null;
        }
        Id targetId = toId(recordId);
        Schema.DescribeSObjectResult describe = targetId.getSObjectType().getDescribe();
        if (!StashUtil.parseList(p.Allowed_Objects__c).contains(describe.getName().toLowerCase())) {
            throw StashUtil.fail(CANNOT_ACCEPT);
        }
        List<SObject> exists = Database.queryWithBinds(
            'SELECT Id FROM ' + describe.getName() + ' WHERE Id = :rid LIMIT 1',
            new Map<String, Object>{ 'rid' => targetId },
            AccessLevel.SYSTEM_MODE
        );
        if (exists.isEmpty()) {
            throw StashUtil.fail(CANNOT_ACCEPT);
        }
        return targetId;
    }

    private static Id toId(String recordId) {
        try {
            return Id.valueOf(recordId);
        } catch (Exception e) {
            throw StashUtil.fail(CANNOT_ACCEPT);
        }
    }
}

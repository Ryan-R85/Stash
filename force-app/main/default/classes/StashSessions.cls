/**
 * Creates and looks up Stash sessions. Runs without sharing, because guests have no access to
 * Stash_Session__c: every access decision is made in code instead.
 */
public without sharing class StashSessions {

    private static final Decimal DEFAULT_MAX_SIZE_MB = 100;
    private static final Integer DEFAULT_SESSION_MINUTES = 120;
    private static final Decimal DEFAULT_MAX_TOTAL_MB = 500;

    /**
     * Starts a session for a request, after every limit and target check.
     * @param r The request from the page or flow.
     * @return The new session's state.
     */
    public static StashController.SessionState create(StashController.SessionRequest r) {
        Stash_Profile__mdt p = StashProfiles.findProfile(r.profile);
        StashProfiles.requireSite(p);
        StashLimits.checkRequestSize(r);
        StashLimits.checkOpenSessions(p);

        Stash_Session__c s = new Stash_Session__c(
            Token__c = EncodingUtil.convertToHex(Crypto.generateAesKey(128)),
            Profile__c = p.DeveloperName,
            Max_Files__c = StashLimits.maxFilesFor(p, r.maxFilesOverride),
            Max_File_Size_MB__c = p.Max_File_Size_MB__c != null ? p.Max_File_Size_MB__c : DEFAULT_MAX_SIZE_MB,
            Max_Total_MB__c = p.Max_Total_MB__c != null ? p.Max_Total_MB__c : DEFAULT_MAX_TOTAL_MB,
            Closed__c = false,
            Expires_At__c = Datetime.now().addMinutes(p.Session_Minutes__c != null ? Integer.valueOf(p.Session_Minutes__c) : DEFAULT_SESSION_MINUTES)
        );
        Id targetId = StashProfiles.validateTarget(r.recordId, p, r.recordKey);
        s.Target_Record_Id__c = targetId == null ? null : String.valueOf(targetId);
        s.Allowed_Extensions__c = StashLimits.narrowedExtensions(p, r.extensionsOverride);
        s.Box_Key__c = boxKey(r.boxId, r.extensionsOverride, r.variables);
        s.Name_Template__c = StashNaming.resolveSessionTemplate(
            p.Name_Template__c, targetId, StashNaming.parseVariables(r.variables)
        );
        insert as system s;
        return StashState.build(s);
    }

    /**
     * Which box this session belongs to. A named box uses its name. Otherwise boxes are told apart by
     * their own settings (file types and name variables). No settings at all means the default box.
     * @param boxId The box name, may be blank.
     * @param extensionsOverride The box's file types, may be blank.
     * @param variables The box's name variables, may be blank.
     * @return A short key, or null for the default box.
     */
    @TestVisible
    private static String boxKey(String boxId, String extensionsOverride, String variables) {
        String raw = String.isNotBlank(boxId) ? 'n:' + boxId.trim().toLowerCase()
            : (String.isBlank(extensionsOverride) && String.isBlank(variables)) ? null
            : 's:' + (extensionsOverride == null ? '' : extensionsOverride.toLowerCase().replace(' ', '')) + '|' + (variables == null ? '' : variables);
        if (raw == null) {
            return null;
        }
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(raw))).substring(0, 32);
    }

    /**
     * Finds a session by its token.
     * @param token The session token.
     * @return The session, or null.
     */
    public static Stash_Session__c loadSession(String token) {
        if (String.isBlank(token)) {
            return null;
        }
        List<Stash_Session__c> rows = [
            SELECT Id, Token__c, Profile__c, Max_Files__c, Max_File_Size_MB__c, Allowed_Extensions__c,
                   Target_Record_Id__c, Name_Template__c, Expires_At__c, Box_Key__c, Closed__c, Max_Total_MB__c
            FROM Stash_Session__c
            WHERE Token__c = :token
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    /**
     * Files uploaded in THIS session, from Stash's own file records (guests cannot read Salesforce Files).
     * @param s The session.
     * @return How many files it holds.
     */
    public static Integer countUsed(Stash_Session__c s) {
        return [SELECT COUNT() FROM Stash_File__c WHERE Session__c = :s.Id WITH SYSTEM_MODE];
    }
}

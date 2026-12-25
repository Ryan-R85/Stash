/** Session lookups for the ContentVersion trigger: tokens in a batch, their sessions, and what they have used. */
public without sharing class StashTokens {

    /**
     * Tokens carried by a batch of new files.
     * @param rows The new files.
     * @return The distinct tokens.
     */
    public static Set<String> tokensOf(List<ContentVersion> rows) {
        Set<String> tokens = new Set<String>();
        for (ContentVersion cv : rows) {
            if (String.isNotBlank(cv.Stash_Token_fileupload__c)) {
                tokens.add(cv.Stash_Token_fileupload__c);
            }
        }
        return tokens;
    }

    /**
     * Loads the sessions for some tokens.
     * @param tokens The tokens.
     * @return The sessions by token.
     */
    public static Map<String, Stash_Session__c> loadSessions(Set<String> tokens) {
        return byToken([
            SELECT Id, Token__c, Max_Files__c, Max_File_Size_MB__c, Max_Total_MB__c, Allowed_Extensions__c,
                   Target_Record_Id__c, Name_Template__c, Expires_At__c, Closed__c
            FROM Stash_Session__c
            WHERE Token__c IN :tokens
            WITH SYSTEM_MODE
        ]);
    }

    /**
     * Loads the sessions for some tokens and locks them until the transaction ends, so parallel uploads
     * cannot slip past the limits together.
     * @param tokens The tokens.
     * @return The sessions by token.
     */
    public static Map<String, Stash_Session__c> lockSessions(Set<String> tokens) {
        return byToken([
            SELECT Id, Token__c, Profile__c, Max_Files__c, Max_File_Size_MB__c, Max_Total_MB__c, Allowed_Extensions__c,
                   Target_Record_Id__c, Name_Template__c, Expires_At__c, Closed__c
            FROM Stash_Session__c
            WHERE Token__c IN :tokens
            WITH SYSTEM_MODE
            FOR UPDATE
        ]);
    }

    private static Map<String, Stash_Session__c> byToken(List<Stash_Session__c> rows) {
        Map<String, Stash_Session__c> out = new Map<String, Stash_Session__c>();
        for (Stash_Session__c s : rows) {
            out.put(s.Token__c, s);
        }
        return out;
    }

    /**
     * Bytes already stored for a session.
     * @param s The session.
     * @return The total size.
     */
    public static Decimal usedBytes(Stash_Session__c s) {
        List<AggregateResult> agg = [
            SELECT SUM(Size_Bytes__c) total FROM Stash_File__c WHERE Session__c = :s.Id WITH SYSTEM_MODE
        ];
        Object v = agg.isEmpty() ? null : agg[0].get('total');
        return v == null ? 0 : (Decimal) v;
    }

    /**
     * Whether a session has run out of time.
     * @param s The session.
     * @return True when it has expired.
     */
    public static Boolean isExpired(Stash_Session__c s) {
        return s.Expires_At__c == null || s.Expires_At__c < Datetime.now();
    }
}

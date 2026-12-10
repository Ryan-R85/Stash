/** Renames new files before insert, using the name template stored on their session. */
public without sharing class StashRename {

    /**
     * Gives every file of a known, live session its final title.
     * @param rows The ContentVersion rows being inserted.
     */
    public static void run(List<ContentVersion> rows) {
        Set<String> tokens = StashTokens.tokensOf(rows);
        if (tokens.isEmpty()) {
            return;
        }
        Map<String, Stash_Session__c> sessions = StashTokens.loadSessions(tokens);
        Map<Id, Integer> used = new Map<Id, Integer>();
        Map<Id, Integer> renamed = new Map<Id, Integer>();

        for (ContentVersion cv : rows) {
            Stash_Session__c s = sessions.get(cv.Stash_Token_fileupload__c);
            if (s == null || String.isBlank(s.Name_Template__c) || StashTokens.isExpired(s) || s.Closed__c == true) {
                continue;
            }
            cv.Title = StashNaming.fileTitle(s.Name_Template__c, originalName(cv), nextIndex(s, used, renamed));
        }
    }

    private static Integer nextIndex(Stash_Session__c s, Map<Id, Integer> used, Map<Id, Integer> renamed) {
        if (!used.containsKey(s.Id)) {
            used.put(s.Id, StashSessions.countUsed(s));
            renamed.put(s.Id, 0);
        }
        renamed.put(s.Id, renamed.get(s.Id) + 1);
        return used.get(s.Id) + renamed.get(s.Id);
    }

    private static String originalName(ContentVersion cv) {
        String original = cv.Title;
        if (String.isBlank(original) && String.isNotBlank(cv.PathOnClient)) {
            original = cv.PathOnClient.contains('.') ? cv.PathOnClient.substringBeforeLast('.') : cv.PathOnClient;
        }
        return original;
    }
}

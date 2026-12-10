/** Shared test data builders for the Stash tests. */
@IsTest
public class StashTestData {

    /**
     * Builds a well-formed 18 character Id string that points at no real record.
     * @param prefix The three character object prefix.
     * @param n A number that makes the id different.
     * @return The id text.
     */
    public static String fakeId(String prefix, Integer n) {
        return prefix + String.valueOf(n).leftPad(12, '0') + 'AAA';
    }

    /**
     * Saves a session with the given limits and allowed file types.
     * @param maxFiles The file cap.
     * @param expires When the session ends.
     * @param extensions The allowed types, may be null.
     * @return The saved session.
     */
    public static Stash_Session__c session(Integer maxFiles, Datetime expires, String extensions) {
        Stash_Session__c s = draft(maxFiles, expires);
        s.Allowed_Extensions__c = extensions;
        insert as system s;
        return s;
    }

    /**
     * Saves a live session (one hour left, five files) with a name template.
     * @param template The name template.
     * @return The saved session.
     */
    public static Stash_Session__c templated(String template) {
        Stash_Session__c s = draft(5, Datetime.now().addHours(1));
        s.Name_Template__c = template;
        insert as system s;
        return s;
    }

    private static Stash_Session__c draft(Integer maxFiles, Datetime expires) {
        return new Stash_Session__c(
            Token__c = 'tok' + String.valueOf(Math.random()).substring(2, 12),
            Profile__c = 'Default',
            Max_Files__c = maxFiles,
            Max_File_Size_MB__c = 5,
            Expires_At__c = expires
        );
    }

    /**
     * Saves a session that is open for another hour.
     * @param maxFiles The file cap.
     * @return The saved session.
     */
    public static Stash_Session__c liveSession(Integer maxFiles) {
        return session(maxFiles, Datetime.now().addHours(1), null);
    }

    /**
     * Uploads a small file under a session token.
     * @param token The session token.
     * @param name The file name.
     */
    public static void upload(String token, String name) {
        Database.insert(new ContentVersion(
            Title = name.substringBeforeLast('.'),
            PathOnClient = name,
            VersionData = Blob.valueOf('hello'),
            Stash_Token_fileupload__c = token
        ), AccessLevel.SYSTEM_MODE);
    }

    /**
     * The titles of the files uploaded under a token, oldest first.
     * @param token The session token.
     * @return The titles.
     */
    public static List<String> titles(String token) {
        List<String> out = new List<String>();
        for (ContentVersion cv : [
            SELECT Title FROM ContentVersion WHERE Stash_Token_fileupload__c = :token
            WITH SYSTEM_MODE ORDER BY CreatedDate, Id
        ]) {
            out.add(cv.Title);
        }
        return out;
    }

    /**
     * A profile that allows uploads to Account records.
     * @param template The name template, may be null.
     * @return The unsaved profile.
     */
    public static Stash_Profile__mdt accountProfile(String template) {
        return new Stash_Profile__mdt(
            DeveloperName = 'Default',
            Allowed_Objects__c = 'Account',
            Max_Files__c = 5,
            Max_File_Size_MB__c = 10,
            Session_Minutes__c = 60,
            Name_Template__c = template
        );
    }

    /**
     * The first file uploaded under a token.
     * @param token The session token.
     * @return The ContentDocument id.
     */
    public static Id firstDocumentId(String token) {
        return [SELECT ContentDocumentId FROM ContentVersion WHERE Stash_Token_fileupload__c = :token LIMIT 1].ContentDocumentId;
    }

    /**
     * Puts some files directly on a record.
     * @param recordId The record.
     * @param count How many files.
     */
    public static void putFilesOnRecord(Id recordId, Integer count) {
        List<ContentVersion> rows = new List<ContentVersion>();
        for (Integer i = 0; i < count; i++) {
            rows.add(new ContentVersion(
                Title = 'existing' + i, PathOnClient = 'existing' + i + '.pdf',
                VersionData = Blob.valueOf('x'), FirstPublishLocationId = recordId
            ));
        }
        insert rows;
    }
}

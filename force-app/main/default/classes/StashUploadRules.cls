/** The per-file rules Stash enforces on every upload: count, type, size and total size. */
public without sharing class StashUploadRules {

    /**
     * File types that can run code or scripts in a browser or on a desktop. They are refused for every
     * profile, even when a profile allows any type.
     */
    @TestVisible private static final Set<String> BLOCKED_EXTENSIONS = new Set<String>{
        'html', 'htm', 'xhtml', 'shtml', 'svg', 'js', 'mjs', 'exe', 'dll', 'bat', 'cmd', 'com', 'scr',
        'msi', 'sh', 'ps1', 'vbs', 'vbe', 'wsf', 'jar', 'php', 'asp', 'aspx', 'jsp', 'swf', 'hta',
        'lnk', 'apk', 'app', 'dmg', 'iso', 'reg'
    };

    /** What one session has used so far in the current batch. */
    public class Usage {
        /** Files already held, plus files accepted in this batch. */
        public Integer count = 0;
        /** Bytes already held, plus bytes accepted in this batch. */
        public Decimal bytes = 0;
    }

    /**
     * The file's extension, as the visitor's file name gives it.
     * @param cv The uploaded version.
     * @return The extension, or blank when there is none.
     */
    public static String extensionOf(ContentVersion cv) {
        String ext = cv.FileExtension;
        if (String.isBlank(ext) && String.isNotBlank(cv.PathOnClient) && cv.PathOnClient.contains('.')) {
            ext = cv.PathOnClient.substringAfterLast('.');
        }
        return ext;
    }

    /**
     * The reason a file is refused, checked in a fixed order.
     * @param s The session the file belongs to.
     * @param cv The file.
     * @param u What the session has used so far.
     * @return The reason, or null when the file fits.
     */
    public static String problemWith(Stash_Session__c s, ContentVersion cv, Usage u) {
        String ext = extensionOf(cv);
        if (u.count >= s.Max_Files__c) {
            return 'File limit reached (' + Integer.valueOf(s.Max_Files__c) + ' max).';
        }
        if (String.isBlank(ext) || BLOCKED_EXTENSIONS.contains(ext.toLowerCase())) {
            return 'This file type is not allowed.';
        }
        return sizeProblem(s, cv, u);
    }

    private static String sizeProblem(Stash_Session__c s, ContentVersion cv, Usage u) {
        String ext = extensionOf(cv);
        Decimal size = cv.ContentSize == null ? 0 : cv.ContentSize;
        Decimal totalCap = (s.Max_Total_MB__c == null ? 500 : s.Max_Total_MB__c) * 1024 * 1024;
        if (u.bytes + size > totalCap) {
            return 'This upload would exceed the total size allowed for one session.';
        }
        if (s.Max_File_Size_MB__c != null && cv.ContentSize != null && cv.ContentSize > s.Max_File_Size_MB__c * 1024 * 1024) {
            return 'File is larger than the ' + s.Max_File_Size_MB__c + ' MB limit.';
        }
        List<String> allowed = StashUtil.parseList(s.Allowed_Extensions__c);
        if (!allowed.isEmpty() && !allowed.contains(ext.toLowerCase())) {
            return 'This file type is not allowed. Allowed: ' + String.join(allowed, ', ') + '.';
        }
        return null;
    }
}

/**
 * Server side of the stashUploader LWC.
 *
 * Runs WITHOUT SHARING and in explicit system mode: guests have no access to Stash_Session__c
 * or custom metadata, so every access decision is made here instead:
 *   - limits, extensions and naming come only from Stash_Profile__mdt, never from the browser
 *   - a target record is accepted only if its object is listed in the profile's Allowed_Objects__c
 *     and it exists. No guest sharing rule is needed.
 *
 * This class holds the entry points the page calls. The work is in StashSessions, StashState, StashProfiles,
 * StashDiagnostics, StashNaming and StashUtil.
 */
public without sharing class StashController {

    /**
     * Keep FALSE in production. While true, unexpected errors return the exception type, message and
     * stack trace to the browser, and the diagnose() method answers. Both are visible to anyone who can
     * call this class, guests included. Turn on only while setting up, then turn off again.
     */
    @TestVisible private static Boolean debugErrors = false;

    /** One diagnostic check result. */
    public class Check {
        @AuraEnabled public String name;
        @AuraEnabled public Boolean ok;
        @AuraEnabled public String detail;
    }

    /** One file shown on the page. */
    public class FileInfo {
        @AuraEnabled public String documentId;
        @AuraEnabled public String name;
        @AuraEnabled public String extension;
        @AuraEnabled public Integer sizeBytes;
    }

    /** What the page needs to know about a session. */
    public class SessionState {
        @AuraEnabled public String token;
        @AuraEnabled public String profile;
        @AuraEnabled public Integer maxFiles;
        @AuraEnabled public Integer remaining;
        @AuraEnabled public Decimal maxFileSizeMb;
        @AuraEnabled public List<String> allowedExtensions;
        @AuraEnabled public List<FileInfo> files;
        @AuraEnabled public List<FileInfo> previousFiles;
        @AuraEnabled public Datetime expiresAt;
    }

    /**
     * What the page asks for when it starts a session. Every field is optional.
     *  - profile: Stash_Profile__mdt DeveloperName. Blank = the site's API name, then "Default".
     *  - recordId: the record the files attach to.
     *  - maxFilesOverride: page-level cap; can only LOWER the profile's limit.
     *  - variables: "Key=Value;Key2=Value2" for {var.Key} in the file name template.
     *  - extensionsOverride: per-box file types (comma separated); can only NARROW the profile's list.
     *  - boxId: name of this upload box. Boxes with different names never show each other's earlier files.
     *  - recordKey: secret for the target record, required when the profile sets Record_Key_Field__c.
     */
    public class SessionRequest {
        @AuraEnabled public String profile;
        @AuraEnabled public String recordId;
        @AuraEnabled public Integer maxFilesOverride;
        @AuraEnabled public String variables;
        @AuraEnabled public String extensionsOverride;
        @AuraEnabled public String boxId;
        @AuraEnabled public String recordKey;

        /** Builds an empty request (used when the page sends one). */
        public SessionRequest() {
            this.profile = null;
        }

        /**
         * Builds a request for a profile.
         * @param profile The profile name.
         */
        public SessionRequest(String profile) {
            this.profile = profile;
        }

        /**
         * Sets the target record.
         * @param value The record id.
         * @return This request.
         */
        public SessionRequest record(String value) {
            this.recordId = value;
            return this;
        }

        /**
         * Sets the page-level file cap.
         * @param value The cap.
         * @return This request.
         */
        public SessionRequest max(Integer value) {
            this.maxFilesOverride = value;
            return this;
        }

        /**
         * Sets the name variables.
         * @param value The variables text.
         * @return This request.
         */
        public SessionRequest vars(String value) {
            this.variables = value;
            return this;
        }

        /**
         * Sets the box's file types.
         * @param value The comma separated types.
         * @return This request.
         */
        public SessionRequest exts(String value) {
            this.extensionsOverride = value;
            return this;
        }

        /**
         * Sets the box name.
         * @param value The box name.
         * @return This request.
         */
        public SessionRequest box(String value) {
            this.boxId = value;
            return this;
        }

        /**
         * Sets the record key.
         * @param value The secret.
         * @return This request.
         */
        public SessionRequest key(String value) {
            this.recordKey = value;
            return this;
        }
    }

    /**
     * Starts an upload session.
     * @param request What the page asks for.
     * @return The new session's state.
     */
    @AuraEnabled
    public static SessionState createSession(SessionRequest request) {
        try {
            return StashSessions.create(request == null ? new SessionRequest() : request);
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw debugFail('Uploads are unavailable right now.', e);
        }
    }

    /**
     * Called when the visitor proceeds (Next). Until then uploaded files are only held on the session.
     * This links them to the session's target record. Safe to call more than once.
     * @param token The session token.
     * @return How many files were linked.
     */
    @AuraEnabled
    public static Integer finalizeSession(String token) {
        return finalizeWith(token, StashAttachAction.CloseMode.KEEP_OPEN);
    }

    /**
     * Called when the visitor finishes (Finish or Submit). Links the files like finalizeSession, and also
     * closes the session so its token stops working for good.
     * @param token The session token.
     * @return How many files were linked.
     */
    @AuraEnabled
    public static Integer finalizeAndClose(String token) {
        return finalizeWith(token, StashAttachAction.CloseMode.CLOSE_SESSION);
    }

    private static Integer finalizeWith(String token, StashAttachAction.CloseMode mode) {
        try {
            Stash_Session__c s = StashSessions.loadSession(token);
            if (s == null || s.Expires_At__c < Datetime.now()) {
                throw StashUtil.fail('Your upload session has expired. Please upload again.');
            }
            if (String.isBlank(s.Target_Record_Id__c)) {
                return 0; // nothing to attach to here; the Attach action handles this case
            }
            return StashAttachAction.attachOne(token, Id.valueOf(s.Target_Record_Id__c), mode).filesAttached;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw debugFail('Could not finish the upload.', e);
        }
    }

    /**
     * Current files and remaining quota for a session.
     * @param token The session token.
     * @return The session's state.
     */
    @AuraEnabled
    public static SessionState getState(String token) {
        try {
            Stash_Session__c s = StashSessions.loadSession(token);
            if (s == null) {
                throw StashUtil.fail('Upload session not found. Reload the page.');
            }
            return StashState.build(s);
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw debugFail('Could not load the upload session.', e);
        }
    }

    /**
     * Lets the visitor remove a file uploaded in this session (frees a slot).
     * @param token The session token.
     * @param documentId The file to remove.
     */
    @AuraEnabled
    public static void removeFile(String token, String documentId) {
        try {
            StashFiles.remove(token, documentId);
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw debugFail('Could not remove the file.', e);
        }
    }

    /**
     * Debug aid: runs the same checks an upload depends on, as the CURRENT user (so as the guest
     * when called from the site), and reports each as ok / not ok with detail.
     * @param token The session token, may be blank.
     * @param profile The profile name, may be blank.
     * @param recordId The target record id, may be blank.
     * @return One entry per check.
     */
    @AuraEnabled
    public static List<Check> diagnose(String token, String profile, String recordId) {
        if (!debugErrors) {
            throw StashUtil.fail('Diagnostics are turned off.');
        }
        return StashDiagnostics.run(token, profile, recordId);
    }

    private static AuraHandledException debugFail(String friendly, Exception e) {
        if (!debugErrors) {
            return StashUtil.fail(friendly);
        }
        String stack = String.isBlank(e.getStackTraceString()) ? '' : ' | ' + e.getStackTraceString().replace('\n', ' > ');
        String detail = friendly + ' [' + e.getTypeName() + ': ' + e.getMessage() + ' | line ' + e.getLineNumber() + stack + ']';
        return StashUtil.fail(detail.length() > 900 ? detail.substring(0, 900) : detail);
    }
}

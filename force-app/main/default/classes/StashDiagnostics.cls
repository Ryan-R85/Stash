/**
 * Debug aid behind StashController.diagnose. Runs the same checks an upload depends on, as the CURRENT
 * user (so as the guest when called from the site), and reports each as ok / not ok with detail.
 */
public without sharing class StashDiagnostics {

    /**
     * Runs every check.
     * @param token The session token, may be blank.
     * @param profile The profile name, may be blank.
     * @param recordId The target record id, may be blank.
     * @return One entry per check.
     */
    public static List<StashController.Check> run(String token, String profile, String recordId) {
        List<StashController.Check> out = new List<StashController.Check>();
        String site = Site.getName();
        out.add(check('Running as', true, UserInfo.getUserType() + ' user, site: ' + (site == null ? '(none)' : site)));
        Stash_Profile__mdt p = checkProfile(out, profile);
        checkTarget(out, p, recordId);
        checkFieldAccess(out);
        checkSession(out, token);
        checkFiles(out, token);
        checkOrgLimits(out);
        return out;
    }

    private static StashController.Check check(String name, Boolean ok, String detail) {
        StashController.Check c = new StashController.Check();
        c.name = name;
        c.ok = ok;
        c.detail = detail;
        return c;
    }

    private static Stash_Profile__mdt checkProfile(List<StashController.Check> out, String profile) {
        try {
            Stash_Profile__mdt p = StashProfiles.findProfile(profile);
            out.add(check('Profile', true, p.DeveloperName + ': max ' + p.Max_Files__c + ' files, '
                + p.Max_File_Size_MB__c + ' MB, objects=' + p.Allowed_Objects__c + ', template=' + p.Name_Template__c));
            return p;
        } catch (Exception e) {
            out.add(check('Profile', false, e.getMessage()));
            return null;
        }
    }

    private static void checkTarget(List<StashController.Check> out, Stash_Profile__mdt p, String recordId) {
        if (String.isBlank(recordId)) {
            out.add(check('Target record', true, 'None passed. Files stay on the session until the Attach action links them.'));
            return;
        }
        if (p == null) {
            return;
        }
        try {
            Id target = StashProfiles.validateTarget(recordId, p);
            out.add(check('Target record', true, String.valueOf(target) + ' (' + target.getSObjectType().getDescribe().getName() + ') is allowed and exists'));
        } catch (Exception e) {
            out.add(check('Target record', false, e.getMessage() + ' (record ' + recordId + ')'));
        }
    }

    private static void checkFieldAccess(List<StashController.Check> out) {
        try {
            Schema.DescribeFieldResult f = ContentVersion.Stash_Token_fileupload__c.getDescribe();
            out.add(check('Field access: Stash Token (read)', f.isAccessible(), f.isAccessible() ? 'ok' : 'Give this user Read on Content Version > Stash Token'));
            out.add(check('Field access: Stash Token (edit)', f.isUpdateable(), f.isUpdateable() ? 'ok' : 'Give this user Edit on Content Version > Stash Token. Uploads fail without it.'));
        } catch (Exception e) {
            out.add(check('Field access: Stash Token', false, e.getMessage()));
        }
    }

    private static void checkSession(List<StashController.Check> out, String token) {
        try {
            if (String.isBlank(token)) {
                out.add(check('Session', false, 'No session token yet. Session creation failed, see the error above.'));
                return;
            }
            Stash_Session__c s = StashSessions.loadSession(token);
            if (s == null) {
                out.add(check('Session', false, 'Token not found in the org.'));
                return;
            }
            Long minutes = (s.Expires_At__c.getTime() - Datetime.now().getTime()) / 60000;
            out.add(check('Session', minutes > 0, 'expires in ' + minutes + ' min, '
                + Math.max(0, Integer.valueOf(s.Max_Files__c) - StashSessions.countUsed(s)) + ' of ' + Integer.valueOf(s.Max_Files__c) + ' files left'));
        } catch (Exception e) {
            out.add(check('Session', false, e.getMessage()));
        }
    }

    private static void checkFiles(List<StashController.Check> out, String token) {
        try {
            Stash_Session__c cur = String.isBlank(token) ? null : StashSessions.loadSession(token);
            if (cur == null) {
                return;
            }
            Integer viaCount = StashSessions.countUsed(cur);
            Integer viaList = StashState.build(cur).files.size();
            out.add(check('Files found for this session', viaCount > 0 && viaList > 0,
                'count query=' + viaCount + ', list query=' + viaList));
        } catch (Exception e) {
            out.add(check('Files found for this session', false, e.getMessage()));
        }
    }

    private static void checkOrgLimits(List<StashController.Check> out) {
        try {
            Map<String, System.OrgLimit> limits = System.OrgLimits.getMap();
            for (String key : new List<String>{ 'DataStorageMB', 'FileStorageMB' }) {
                if (limits.containsKey(key)) {
                    System.OrgLimit l = limits.get(key);
                    out.add(check('Org limit: ' + key, l.getValue() < l.getLimit(), 'value ' + l.getValue() + ', limit ' + l.getLimit()));
                }
            }
        } catch (Exception e) {
            out.add(check('Org limits', false, e.getMessage()));
        }
    }
}

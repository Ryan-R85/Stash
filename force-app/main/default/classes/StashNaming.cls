/**
 * File renaming for Stash uploads.
 *
 * Templates (set by an admin on the Stash Profile) are resolved in two stages:
 *   1. At session start: {record.FieldApiName} and {var.Key} are filled in. Record fields are read
 *      server-side, so a visitor can never change them. {var.Key} values come from the flow/page.
 *   2. Per file, in the ContentVersion trigger: {original} {index} {date} {time} {datetime}.
 *
 * Names are sanitised and the file extension is never touched.
 */
public without sharing class StashNaming {

    private static final Pattern RECORD_TOKEN = Pattern.compile('\\{record\\.([A-Za-z0-9_]+)\\}');
    private static final Pattern VAR_TOKEN = Pattern.compile('(?i)\\{var\\.([A-Za-z0-9_]+)\\}');
    private static final Integer MAX_NAME_LENGTH = 100;

    /**
     * "Project=Acme;Region=West" -> {project: Acme, region: West} (keys lower-cased).
     * @param raw The variables text.
     * @return The variables by lower case key.
     */
    public static Map<String, String> parseVariables(String raw) {
        Map<String, String> out = new Map<String, String>();
        if (String.isBlank(raw)) {
            return out;
        }
        // The browser can send anything here, so bound the work.
        String bounded = raw.length() > 2000 ? raw.substring(0, 2000) : raw;
        for (String pair : bounded.split(';')) {
            Integer eq = pair.indexOf('=');
            if (eq > 0) {
                out.put(pair.substring(0, eq).trim().toLowerCase(), sanitize(pair.substring(eq + 1)));
            }
        }
        return out;
    }

    /**
     * Removes characters that are unsafe in file names and caps the length.
     * @param value The text to clean.
     * @return The cleaned text.
     */
    public static String sanitize(String value) {
        if (String.isBlank(value)) {
            return '';
        }
        String cleaned = value.replaceAll('[\\\\/:*?"<>|{}\\r\\n\\t]', ' ').replaceAll('\\s+', ' ').trim();
        if (cleaned.length() > MAX_NAME_LENGTH) {
            cleaned = cleaned.substring(0, MAX_NAME_LENGTH).trim();
        }
        return cleaned;
    }

    /**
     * Stage 1. Returns null when there is no template.
     * @param template The profile's name template.
     * @param recordId The target record, may be null.
     * @param vars The {var.Key} values.
     * @return The template with record fields and variables filled in.
     */
    public static String resolveSessionTemplate(String template, Id recordId, Map<String, String> vars) {
        if (String.isBlank(template)) {
            return null;
        }
        String out = replaceTokens(template, VAR_TOKEN, vars);
        out = replaceTokens(out, RECORD_TOKEN, recordValues(out, recordId));
        return out.length() > 255 ? out.substring(0, 255) : out;
    }

    private static Map<String, String> recordValues(String template, Id recordId) {
        Map<String, String> recordValues = new Map<String, String>();
        if (recordId == null) {
            return recordValues;
        }
        Schema.DescribeSObjectResult describe = recordId.getSObjectType().getDescribe();
        Set<String> wanted = wantedFields(template, describe.fields.getMap());
        if (wanted.isEmpty()) {
            return recordValues;
        }
        String soql = 'SELECT ' + String.join(new List<String>(wanted), ',')
            + ' FROM ' + describe.getName() + ' WHERE Id = :rid LIMIT 1';
        List<SObject> rows = Database.queryWithBinds(
            soql, new Map<String, Object>{ 'rid' => recordId }, AccessLevel.SYSTEM_MODE
        );
        for (SObject row : rows) {
            for (String field : wanted) {
                Object value = row.get(field);
                recordValues.put(field, value == null ? '' : sanitize(String.valueOf(value)));
            }
        }
        return recordValues;
    }

    private static Set<String> wantedFields(String template, Map<String, Schema.SObjectField> fieldMap) {
        Set<String> wanted = new Set<String>();
        Matcher m = RECORD_TOKEN.matcher(template);
        while (m.find()) {
            String field = m.group(1).toLowerCase();
            if (fieldMap.containsKey(field)) {
                wanted.add(field);
            }
        }
        return wanted;
    }

    /**
     * Stage 2. Returns the new Title (no extension).
     * @param template The session's name template.
     * @param original The visitor's file name.
     * @param index Position of the file in the session.
     * @return The cleaned title.
     */
    public static String fileTitle(String template, String original, Integer index) {
        if (String.isBlank(template)) {
            return original;
        }
        Datetime now = Datetime.now();
        Boolean unique = template.contains('{original}') || template.contains('{index}');
        String title = template
            .replace('{original}', original == null ? '' : original)
            .replace('{index}', String.valueOf(index))
            .replace('{datetime}', now.format('yyyyMMdd-HHmmss'))
            .replace('{date}', now.format('yyyy-MM-dd'))
            .replace('{time}', now.format('HHmmss'));
        title = sanitize(title);
        // A blank record name leaves stray separators at the ends. Trim them.
        title = title.replaceAll('^[\\s_\\-.]+|[\\s_\\-.]+$', '');
        if (String.isBlank(title)) {
            return original;
        }
        // A template with no per-file token would give every file the same name.
        return unique ? title : sanitize(title + '-' + index);
    }

    /**
     * Replaces each token with its value, or nothing when the value is missing.
     * @param input The text.
     * @param p The token pattern.
     * @param values The values by lower case key.
     * @return The filled text.
     */
    private static String replaceTokens(String input, Pattern p, Map<String, String> values) {
        Matcher m = p.matcher(input);
        String result = '';
        Integer last = 0;
        while (m.find()) {
            result += input.substring(last, m.start());
            String key = m.group(1).toLowerCase();
            result += values.containsKey(key) ? values.get(key) : '';
            last = m.end();
        }
        return result + input.substring(last);
    }
}

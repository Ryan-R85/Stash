/** Small shared helpers for Stash. */
public without sharing class StashUtil {

    /**
     * Builds an error whose message the page can show to the visitor.
     * @param message The text to show.
     * @return The exception to throw.
     */
    public static AuraHandledException fail(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }

    /**
     * Splits a comma separated setting into lower case values without dots.
     * @param csv The setting text.
     * @return The cleaned values.
     */
    public static List<String> parseList(String csv) {
        List<String> out = new List<String>();
        if (String.isBlank(csv)) {
            return out;
        }
        for (String part : csv.split(',')) {
            String item = part.trim();
            item = item.startsWith('.') ? item.substring(1) : item;
            if (String.isNotBlank(item)) {
                out.add(item.toLowerCase());
            }
        }
        return out;
    }
}

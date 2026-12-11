/**
 * Lists an object's fields for the vendored flow combobox (fsc_flowCombobox), which expects this shape.
 * Replaces FieldSelectorController from the Flow Actions Base Pack so Stash Improved needs no other package.
 */
public with sharing class StashImprovedFieldList {

    /** One field. */
    public class Field {
        /** The API name. */
        @AuraEnabled public String name;
        /** The label. */
        @AuraEnabled public String label;
        /** The data type. */
        @AuraEnabled public String type;
        /** For a lookup, the parent object. */
        @AuraEnabled public String parentObjectName;
        /** For a lookup, the relationship name. */
        @AuraEnabled public String relationshipName;
    }

    /**
     * The fields of an object.
     * @param objectName The object API name.
     * @return One entry per field, or null when the object is not found.
     */
    @AuraEnabled(cacheable=true)
    public static List<Field> getObjectFields(String objectName) {
        Schema.SObjectType token = Schema.getGlobalDescribe().get(objectName);
        if (token == null) {
            return null;
        }
        List<Field> fields = new List<Field>();
        for (Schema.SObjectField f : token.getDescribe().fields.getMap().values()) {
            Schema.DescribeFieldResult d = f.getDescribe();
            Field out = new Field();
            out.name = d.getName();
            out.label = d.getLabel();
            out.type = d.getType().name();
            if (d.getReferenceTo().size() == 1) {
                out.parentObjectName = d.getReferenceTo()[0].getDescribe().getName();
                out.relationshipName = d.getRelationshipName();
            }
            fields.add(out);
        }
        return fields;
    }
}

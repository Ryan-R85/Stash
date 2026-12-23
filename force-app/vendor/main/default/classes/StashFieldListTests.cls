/** Tests for the field list used by the setup panel. */
@IsTest
private class StashFieldListTests {

    @IsTest
    static void listsFieldsOfAKnownObject() {
        Test.startTest();
        List<StashFieldList.Field> fields = StashFieldList.getObjectFields('ContentVersion');
        Test.stopTest();
        Assert.isNotNull(fields, 'ContentVersion should be found');
        Boolean sawLookup = false;
        for (StashFieldList.Field f : fields) {
            Assert.isNotNull(f.name, 'Every field has a name');
            if (f.parentObjectName != null) {
                sawLookup = true;
            }
        }
        Assert.isTrue(sawLookup, 'ContentVersion has at least one lookup');
    }

    @IsTest
    static void unknownObjectReturnsNull() {
        Assert.isNull(StashFieldList.getObjectFields('Not_An_Object__c'), 'Unknown object gives null');
    }
}

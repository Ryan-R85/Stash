trigger StashVersionTrigger on ContentVersion (before insert, after insert) {
    if (Trigger.isBefore) {
        StashTriggerHandler.beforeInsert(Trigger.new);
    } else {
        StashTriggerHandler.afterInsert(Trigger.new);
    }
}

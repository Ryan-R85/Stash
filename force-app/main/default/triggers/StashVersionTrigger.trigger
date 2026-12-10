trigger StashVersionTrigger on ContentVersion (before insert, after insert) {
    StashTriggerHandler.run();
}

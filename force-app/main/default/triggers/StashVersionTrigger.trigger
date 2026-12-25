trigger StashVersionTrigger on ContentVersion (before insert, after insert) {
    StashService.runTrigger();
}

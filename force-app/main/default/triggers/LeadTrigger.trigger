trigger LeadTrigger on Lead (after insert, after update) {
    LeadSlackNotifier.handle(Trigger.new, Trigger.isInsert ? null : Trigger.oldMap);
    LeadSlackTriggerHandler.handle(Trigger.new, Trigger.isInsert ? null : Trigger.oldMap);
}
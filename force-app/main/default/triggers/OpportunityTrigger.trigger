trigger OpportunityTrigger on Opportunity (after insert, after update) {
    OpportunitySlackTriggerHandler.handle( Trigger.new, Trigger.isInsert ? null : Trigger.oldMap);
}
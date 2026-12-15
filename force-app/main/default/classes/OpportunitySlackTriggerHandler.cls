public with sharing class OpportunitySlackTriggerHandler {

    // Stops the same Opportunity being queued twice in one transaction
    private static Set<Id> alreadyQueued = new Set<Id>();
    private static Set<Id> alreadyWelcomed = new Set<Id>();

    public static void handle(List<Opportunity> newList, Map<Id, Opportunity> oldMap) {
        List<Id> toCreate = new List<Id>();
        List<Id> toWelcome = new List<Id>();

        for (Opportunity opp : newList) {
            Boolean noChannel = String.isBlank(opp.Slack_Channel_Id__c);

            // NEW: created with a channel already (came from a converted Lead):
            // don't create a channel, just send the welcome message to it
            if (oldMap == null && !noChannel) {
                toWelcome.add(opp.Id);
                continue;
            }

            Boolean isQualification = opp.StageName == 'Qualification';

            // Insert: stage is Qualification
            // Update: stage has just changed to Qualification
            Boolean stageTrigger = (oldMap == null) ? isQualification : isQualification && oldMap.get(opp.Id).StageName != 'Qualification';

            if (stageTrigger && noChannel && !alreadyQueued.contains(opp.Id)) {
                toCreate.add(opp.Id);
                alreadyQueued.add(opp.Id);
            }
        }

        sendWelcome(toWelcome);

        if (toCreate.isEmpty()) return;

        if (!canEnqueue()) {
            System.debug(LoggingLevel.WARN, 'Slack channel not queued for: ' + toCreate);
            return;
        }

        SlackOppChannelService.run(toCreate);
    }

    /** Posts the Opportunity welcome message into its existing channel. */
    public static void sendWelcome(List<Id> oppIds) {
        List<Id> ids = new List<Id>();
        for (Id oppId : oppIds) {
            if (alreadyWelcomed.add(oppId)) ids.add(oppId);
        }
        if (ids.isEmpty()) return;
        if (!canEnqueue()) {
            System.debug(LoggingLevel.WARN, 'Slack welcome not queued for: ' + ids);
            return;
        }
        System.enqueueJob(new SlackOppWelcomeJob(ids));
    }

    // Queueables can't be started from batch/future contexts or when the limit is used up
    public static Boolean canEnqueue() {
        return !System.isBatch() && !System.isFuture()
            && Limits.getQueueableJobs() < Limits.getLimitQueueableJobs();
    }
}
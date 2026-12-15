/**
 * Called from LeadTrigger (after insert, after update).
 *   Insert : DM the owner (existing LeadSlackNotifier) + create the Lead channel (SlackLeadChannelService)
 *   Update : DM the new owner on reassignment (LeadSlackNotifier)
 *            On conversion: if Lead Field Mapping didn't already copy Slack_Channel_Id__c to the
 *            new Opportunity, copy it here and send the Opportunity welcome message.
 */
public with sharing class LeadSlackTriggerHandler {

    @TestVisible static Boolean skipChannelJob = false; // lets LeadSlackNotifierTest test the DM alone

    private static Set<Id> channelQueued = new Set<Id>();

    public static void handle(List<Lead> newList, Map<Id, Lead> oldMap) {
        LeadSlackNotifier.handle(newList, oldMap);

        if (oldMap == null) {
            queueChannels(newList);
        } else {
            copyChannelOnConversion(newList, oldMap);
        }
    }

    static void queueChannels(List<Lead> leads) {
        List<Id> ids = new List<Id>();
        for (Lead l : leads) {
            if (!l.IsConverted && String.isBlank(l.Slack_Channel_Id__c) && channelQueued.add(l.Id)) {
                ids.add(l.Id);
            }
        }
        if (ids.isEmpty() || skipChannelJob) return;

        if (!OpportunitySlackTriggerHandler.canEnqueue()) {
            System.debug(LoggingLevel.WARN, 'Lead Slack channel not queued for: ' + ids);
            return;
        }
        SlackLeadChannelService.run(ids);
    }

    static void copyChannelOnConversion(List<Lead> leads, Map<Id, Lead> oldMap) {
        Map<Id, String> channelByOpp = new Map<Id, String>();
        for (Lead l : leads) {
            if (l.IsConverted && !oldMap.get(l.Id).IsConverted
                    && l.ConvertedOpportunityId != null
                    && String.isNotBlank(l.Slack_Channel_Id__c)) {
                channelByOpp.put(l.ConvertedOpportunityId, l.Slack_Channel_Id__c);
            }
        }
        if (channelByOpp.isEmpty()) return;

        // Only Opportunities that Field Mapping didn't already fill (those already got their welcome)
        List<Opportunity> toUpdate = new List<Opportunity>();
        for (Opportunity o : [SELECT Id FROM Opportunity
                              WHERE Id IN :channelByOpp.keySet() AND Slack_Channel_Id__c = null]) {
            toUpdate.add(new Opportunity(Id = o.Id, Slack_Channel_Id__c = channelByOpp.get(o.Id)));
        }
        if (toUpdate.isEmpty()) return;

        List<Id> copied = new List<Id>();
        List<Database.SaveResult> results = Database.update(toUpdate, false); // never block the conversion
        for (Integer i = 0; i < results.size(); i++) {
            if (results[i].isSuccess()) copied.add(toUpdate[i].Id);
        }
        OpportunitySlackTriggerHandler.sendWelcome(copied);
    }
}
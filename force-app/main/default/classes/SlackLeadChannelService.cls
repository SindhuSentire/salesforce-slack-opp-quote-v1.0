/**
 * Same flow as SlackOppChannelService, for Leads. Runs when a Lead is created:
 *   1. Create channel named after the Lead, e.g. pat-rivera  (retries with "-<last 4 of Id>" if the name is taken)
 *   2. Add the Lead Owner (skipped for Queues / owners without Slack)
 *   3. Post the welcome message
 *   4. Slack Connect invite to the customer who requested the lead (Lead.Email)
 *   5. Save Slack_Channel_Id__c / Invite Id / Status / Error on the Lead
 * The Opportunity created from this Lead reuses the channel (Lead Field Mapping), so
 * SlackOppChannelService skips it and only a welcome message is posted.
 *
 * Uses the existing SlackApi class (Named Credential Slack_API).
 * Callouts per Lead: up to 6, so 15 Leads per job stays under the 100 limit.
 */
public with sharing class SlackLeadChannelService {

    public static final Integer BATCH_SIZE = 15;

    public static void run(List<Id> leadIds) {
        if (leadIds == null || leadIds.isEmpty()) return;
        System.enqueueJob(new SlackLeadChannelJob(leadIds));
    }

    public class SlackLeadChannelJob implements Queueable, Database.AllowsCallouts {
        List<Id> leadIds;
        public SlackLeadChannelJob(List<Id> leadIds) { this.leadIds = leadIds; }

        public void execute(QueueableContext ctx) {
            List<Id> thisJob = new List<Id>();
            List<Id> nextJob = new List<Id>();
            for (Integer i = 0; i < leadIds.size(); i++) {
                if (i < BATCH_SIZE) thisJob.add(leadIds[i]); else nextJob.add(leadIds[i]);
            }

            List<Lead> leadUpdates = new List<Lead>();
            List<Opportunity> oppUpdates = new List<Opportunity>();

            // Re-query: Lead Assignment Rules run after the trigger, so the final owner is only known now
            for (Lead l : [
                    SELECT Id, Name, Company, Email, OwnerId, Owner.Email, Slack_Channel_Id__c,
                           IsConverted, ConvertedOpportunityId, ConvertedOpportunity.Slack_Channel_Id__c
                    FROM Lead WHERE Id IN :thisJob]) {

                if (String.isNotBlank(l.Slack_Channel_Id__c)) continue; // already has a channel

                String channelId;
                String inviteId;
                String status;
                String error;
                try {
                    // 1. Create channel
                    // Channel named after the Lead, e.g. "Pat Rivera" -> pat-rivera
                    String chName = l.Name.toLowerCase().replaceAll('[^a-z0-9]+', '-')
                        .replaceAll('^-+|-+$', '').left(70).removeEnd('-');
                    if (String.isBlank(chName)) chName = 'lead-' + String.valueOf(l.Id).right(4).toLowerCase();
                    Map<String, Object> ch;
                    try {
                        ch = call('conversations.create',
                            new Map<String, Object>{ 'name' => chName, 'is_private' => false });
                    } catch (CalloutException e) {
                        if (!e.getMessage().endsWith('name_taken')) throw e;
                        ch = call('conversations.create', new Map<String, Object>{
                            'name' => chName + '-' + String.valueOf(l.Id).right(4).toLowerCase(),
                            'is_private' => false });
                    }
                    channelId = (String) ((Map<String, Object>) ch.get('channel')).get('id');

                    // 2. Add the Lead Owner (a Queue has no Slack user)
                    if (l.OwnerId.getSObjectType() == User.SObjectType) {
                        String ownerSlackId = lookupUser(l.Owner.Email);
                        if (ownerSlackId != null) {
                            try {
                                call('conversations.invite',
                                    new Map<String, Object>{ 'channel' => channelId, 'users' => ownerSlackId });
                            } catch (CalloutException e) {
                                // e.g. org_user_not_in_team: don't stop the customer invite
                                System.debug(LoggingLevel.WARN, 'Owner not added: ' + e.getMessage());
                            }
                        }
                    }

                    // 3. Welcome message
                    call('chat.postMessage', new Map<String, Object>{
                        'channel' => channelId,
                        'text' => 'Welcome! This is the shared channel for ' + l.Name
                                  + (String.isBlank(l.Company) ? '' : ' (' + l.Company + ')') + '.' });

                    // 4. Slack Connect invite to the customer who requested the lead
                    if (String.isBlank(l.Email)) {
                        status = 'No Email';
                    } else {
                        Map<String, Object> inv = call('conversations.inviteShared', new Map<String, Object>{
                            'channel' => channelId,
                            'emails' => l.Email,
                            'external_limited' => true });
                        inviteId = (String) inv.get('invite_id');
                        status = 'Invited';
                    }
                } catch (Exception e) {
                    status = 'Failed';
                    error = e.getMessage().left(255);
                }

                // 5. Save (keep channelId even on failure so a rerun doesn't hit name_taken)
                if (l.IsConverted) {
                    // Converted before this job ran: converted Leads can't be edited, so put it on the Opportunity
                    if (channelId != null && l.ConvertedOpportunityId != null
                            && String.isBlank(l.ConvertedOpportunity.Slack_Channel_Id__c)) {
                        oppUpdates.add(new Opportunity(Id = l.ConvertedOpportunityId, Slack_Channel_Id__c = channelId));
                    }
                } else {
                    leadUpdates.add(new Lead(Id = l.Id,
                        Slack_Channel_Id__c = channelId,
                        Slack_Invite_Id__c = inviteId,
                        Slack_Invite_Status__c = status,
                        Slack_Error__c = error));
                }
            }

            // One DML at the end, after all callouts
            Database.update(leadUpdates, false);
            Database.update(oppUpdates, false);

            if (!nextJob.isEmpty() && !Test.isRunningTest()) {
                System.enqueueJob(new SlackLeadChannelJob(nextJob));
            }
        }
    }

    static Map<String, Object> call(String method, Map<String, Object> body) {
        Map<String, Object> r = SlackApi.post(method, body);
        if (r.get('ok') != true) {
            throw new CalloutException(method + ' failed: ' + r.get('error'));
        }
        return r;
    }

    static String lookupUser(String email) {
        if (String.isBlank(email)) return null;
        Map<String, Object> r = SlackApi.get('users.lookupByEmail', new Map<String, String>{ 'email' => email });
        if (r.get('ok') != true) {
            System.debug('Slack lookup failed for ' + email + ': ' + r.get('error'));
            return null;
        }
        return (String) ((Map<String, Object>) r.get('user')).get('id');
    }
}
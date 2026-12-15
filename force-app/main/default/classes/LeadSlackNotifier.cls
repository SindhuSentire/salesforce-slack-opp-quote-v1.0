/**
 * Sends a Slack DM to the Lead Owner when:
 *   - a Lead is created, or
 *   - a Lead is reassigned to a different user.
 *
 * Design notes
 *   - Runs in a Queueable so the trigger never waits on Slack and callouts are allowed.
 *   - The job re-queries the Lead, so it sees the FINAL owner after Lead Assignment
 *     Rules have run (assignment rules run after the after-insert trigger).
 *   - Leads owned by a Queue are skipped (a Queue has no Slack user).
 *   - Bulk safe: max LEADS_PER_JOB leads per job (2 callouts each, under the 100 limit);
 *     the rest are chained into the next job. Owner Slack IDs are cached per job.
 *   - A Slack failure never blocks the Lead save; it is logged and skipped.
 */
public with sharing class LeadSlackNotifier {

    @TestVisible private static final Integer LEADS_PER_JOB = 40;

    // Stops the same Lead being queued twice in one transaction
    private static Set<Id> alreadyQueued = new Set<Id>();

    public static void handle(List<Lead> newList, Map<Id, Lead> oldMap) {
        List<Id> toNotify = new List<Id>();

        for (Lead l : newList) {
            Boolean isNew = (oldMap == null);
            Boolean ownerChanged = !isNew && l.OwnerId != oldMap.get(l.Id).OwnerId;

            if ((isNew || ownerChanged) && !l.IsConverted && alreadyQueued.add(l.Id)) {
                toNotify.add(l.Id);
            }
        }
        if (toNotify.isEmpty()) return;

        // Queueables can't start from batch/future contexts or when the limit is used up
        if (System.isBatch() || System.isFuture()
                || Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
            System.debug(LoggingLevel.WARN, 'Lead Slack DM not queued for: ' + toNotify);
            return;
        }
        System.enqueueJob(new DmJob(toNotify));
    }

    public class DmJob implements Queueable, Database.AllowsCallouts {
        List<Id> leadIds;
        public DmJob(List<Id> leadIds) { this.leadIds = leadIds; }

        public void execute(QueueableContext ctx) {
            List<Id> thisJob = new List<Id>();
            List<Id> nextJob = new List<Id>();
            for (Integer i = 0; i < leadIds.size(); i++) {
                if (i < LEADS_PER_JOB) thisJob.add(leadIds[i]); else nextJob.add(leadIds[i]);
            }

            Map<String, String> slackIdByEmail = new Map<String, String>();
            String baseUrl = URL.getOrgDomainUrl().toExternalForm();

            for (Lead l : [
                    SELECT Id, Name, Company, Email, Phone, LeadSource, Status, OwnerId, Owner.Email
                    FROM Lead
                    WHERE Id IN :thisJob AND IsConverted = false]) {
                try {
                    // Skip Leads still owned by a Queue
                    if (l.OwnerId.getSObjectType() != User.SObjectType) continue;

                    String ownerEmail = l.Owner.Email;
                    if (String.isBlank(ownerEmail)) continue;

                    if (!slackIdByEmail.containsKey(ownerEmail)) {
                        slackIdByEmail.put(ownerEmail, lookupUser(ownerEmail));
                    }
                    String slackUserId = slackIdByEmail.get(ownerEmail);
                    if (slackUserId == null) continue;

                    // Posting to a user ID delivers a DM from the app (App Home > Messages)
                    call('chat.postMessage', buildMessage(slackUserId, l, baseUrl));
                } catch (Exception e) {
                    System.debug(LoggingLevel.ERROR, 'Lead Slack DM failed for ' + l.Id + ': ' + e.getMessage());
                }
            }

            if (!nextJob.isEmpty() && !Test.isRunningTest()) {
                System.enqueueJob(new DmJob(nextJob));
            }
        }
    }

    @TestVisible
    static Map<String, Object> buildMessage(String slackUserId, Lead l, String baseUrl) {
        String link = baseUrl + '/' + l.Id;
        String title = esc(l.Name) + (String.isBlank(l.Company) ? '' : ' – ' + esc(l.Company));

        List<Object> fields = new List<Object>();
        addField(fields, 'Company', l.Company);
        addField(fields, 'Email', l.Email);
        addField(fields, 'Phone', l.Phone);
        addField(fields, 'Lead Source', l.LeadSource);
        addField(fields, 'Status', l.Status);

        List<Object> blocks = new List<Object>{
            new Map<String, Object>{
                'type' => 'section',
                'text' => new Map<String, Object>{
                    'type' => 'mrkdwn',
                    'text' => ':bell: *New lead assigned to you*\n*<' + link + '|' + title + '>*' }
            }
        };
        if (!fields.isEmpty()) {
            blocks.add(new Map<String, Object>{ 'type' => 'section', 'fields' => fields });
        }
        blocks.add(new Map<String, Object>{
            'type' => 'actions',
            'elements' => new List<Object>{
                new Map<String, Object>{
                    'type' => 'button',
                    'text' => new Map<String, Object>{ 'type' => 'plain_text', 'text' => 'Open Lead in Salesforce' },
                    'url' => link,
                    'style' => 'primary' }
            }
        });

        return new Map<String, Object>{
            'channel' => slackUserId,
            'text' => 'New lead assigned to you: ' + l.Name, // notification / fallback text
            'blocks' => blocks,
            'unfurl_links' => false
        };
    }

    static void addField(List<Object> fields, String label, String value) {
        if (String.isNotBlank(value)) {
            fields.add(new Map<String, Object>{ 'type' => 'mrkdwn', 'text' => '*' + label + '*\n' + esc(value) });
        }
    }

    // Slack mrkdwn needs &, < and > escaped
    static String esc(String s) {
        return s == null ? '' : s.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;');
    }

    static String lookupUser(String email) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:Slack_API/users.lookupByEmail?email=' + EncodingUtil.urlEncode(email, 'UTF-8'));
        req.setMethod('GET');
        req.setTimeout(20000);
        Map<String, Object> r = (Map<String, Object>) JSON.deserializeUntyped(new Http().send(req).getBody());
        if (r.get('ok') != true) {
            // users_not_found = owner has no Slack account with this email
            System.debug(LoggingLevel.WARN, 'Slack lookup failed for ' + email + ': ' + r.get('error'));
            return null;
        }
        return (String) ((Map<String, Object>) r.get('user')).get('id');
    }

    static Map<String, Object> call(String method, Map<String, Object> body) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:Slack_API/' + method);
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/json; charset=utf-8');
        req.setBody(JSON.serialize(body));
        req.setTimeout(20000);
        Map<String, Object> r = (Map<String, Object>) JSON.deserializeUntyped(new Http().send(req).getBody());
        if (r.get('ok') != true) {
            throw new CalloutException(method + ' failed: ' + r.get('error'));
        }
        return r;
    }
}
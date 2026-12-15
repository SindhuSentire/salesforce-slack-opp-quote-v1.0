/**
 * Subscriber for Slack_Approval__e (runs as Automated Process unless a PlatformEventSubscriberConfig says otherwise).
 * Only DML and response_url replies (Remote Site Setting); no Named Credential, so the running user doesn't matter.
 * Every outcome, including errors, is reported back in Slack.
 */
public without sharing class SlackApprovalEventHandler {

    @TestVisible private static final Integer MAX_RETRIES = 3;

    public static void handle(List<Slack_Approval__e> events) {
        List<SlackApprovalUpdateJob.Reply> replies = new List<SlackApprovalUpdateJob.Reply>();
        try {
            process(events, replies);
        } catch (EventBus.RetryableException e) {
            throw e;                                            // Salesforce re-delivers the batch
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'SlackApprovalEventHandler: ' + e.getMessage() + '\n' + e.getStackTraceString());
            replies.clear();
            for (Slack_Approval__e ev : events) {
                replies.add(ephemeral(ev, ':warning: Salesforce error while updating the quote: ' + e.getMessage()));
            }
        }
        if (!replies.isEmpty()) System.enqueueJob(new SlackApprovalUpdateJob(replies));
    }

    private static void process(List<Slack_Approval__e> events, List<SlackApprovalUpdateJob.Reply> replies) {
        Set<Id> quoteIds = new Set<Id>();
        for (Slack_Approval__e e : events) {
            Id qid = toQuoteId(e.Quote_Id__c);
            if (qid != null) quoteIds.add(qid);
        }
        Map<Id, Quote> quotes = new Map<Id, Quote>([
            SELECT Id, Name, QuoteNumber, Status, OpportunityId, Opportunity.OwnerId, Opportunity.Owner.IsActive
            FROM Quote WHERE Id IN :quoteIds]);

        Map<Id, Quote> updates = new Map<Id, Quote>();
        Map<Id, Slack_Approval__e> eventByQuote = new Map<Id, Slack_Approval__e>();

        for (Slack_Approval__e e : events) {
            // Server-side re-check: never trust the event alone.
            if (!SlackApprovalConfig.isApprover(e.Slack_User_Id__c)) {
                replies.add(ephemeral(e, ':no_entry: You are not allowed to approve this quote.'));
                continue;
            }
            if (e.Action__c != SlackApprovalConfig.ACTION_APPROVE && e.Action__c != SlackApprovalConfig.ACTION_REJECT) {
                continue;
            }
            Quote q = quotes.get(toQuoteId(e.Quote_Id__c));
            if (q == null) {
                replies.add(ephemeral(e, ':warning: Quote not found in Salesforce (it may have been deleted).'));
                continue;
            }
            if (updates.containsKey(q.Id)) {
                replies.add(ephemeral(e, label(q) + ' is already being updated. No changes made.'));
                continue;
            }
            if (q.Status != SlackApprovalConfig.REQUEST_STATUS) {
                // ephemeral, so a duplicate click never overwrites the "Approved by" message
                replies.add(ephemeral(e, label(q) + ' is already *' + q.Status + '*. No changes made.'));
                continue;
            }
            Boolean approve = e.Action__c == SlackApprovalConfig.ACTION_APPROVE;
            updates.put(q.Id, new Quote(Id = q.Id,
                Status = approve ? SlackApprovalConfig.APPROVE_STATUS : SlackApprovalConfig.REJECT_STATUS));
            eventByQuote.put(q.Id, e);
        }
        if (updates.isEmpty()) return;

        List<Quote> toUpdate = updates.values();
        List<Database.SaveResult> results = Database.update(toUpdate, false);
        List<Task> tasks = new List<Task>();
        Boolean rowLocked = false;

        for (Integer i = 0; i < toUpdate.size(); i++) {
            Quote changed = toUpdate[i];
            Quote q = quotes.get(changed.Id);
            Slack_Approval__e e = eventByQuote.get(changed.Id);
            Boolean approve = changed.Status == SlackApprovalConfig.APPROVE_STATUS;

            if (!results[i].isSuccess()) {
                List<String> msgs = new List<String>();
                for (Database.Error err : results[i].getErrors()) {
                    if (err.getStatusCode() == StatusCode.UNABLE_TO_LOCK_ROW) rowLocked = true;
                    msgs.add(err.getMessage());
                }
                System.debug(LoggingLevel.ERROR, 'Quote ' + q.Id + ' update failed: ' + String.join(msgs, '; '));
                replies.add(ephemeral(e, ':warning: Could not update ' + label(q) + ': ' + String.join(msgs, '; ')));
                continue;
            }

            String reason = (!approve && String.isNotBlank(e.Reason__c)) ? e.Reason__c : null;
            if (q.OpportunityId != null) {
                Task t = new Task(
                    WhatId = q.OpportunityId,
                    Subject = ((approve ? 'Quote approved' : 'Quote rejected') + ' in Slack: ' + label(q)).abbreviate(255),
                    Description = (approve ? 'Approved' : 'Rejected') + ' in Slack by Slack user ' + e.Slack_User_Id__c
                        + ' on ' + System.now().format() + '. Quote ' + label(q) + ' (' + q.Id + ') set to '
                        + changed.Status + '.' + (reason == null ? '' : '\nReason: ' + reason),
                    Status = 'Completed',
                    Priority = 'Normal',
                    ActivityDate = Date.today());
                if (q.Opportunity != null && q.Opportunity.Owner != null && q.Opportunity.Owner.IsActive) {
                    t.OwnerId = q.Opportunity.OwnerId;
                }
                tasks.add(t);
            }
            replies.add(replaceOriginal(e, (approve ? ':white_check_mark: *Approved*' : ':x: *Rejected*')
                + ' by <@' + e.Slack_User_Id__c + '> on ' + slackDate() + ': ' + label(q)
                + ' → Status *' + changed.Status + '*' + (reason == null ? '' : '\n>Reason: ' + reason)));
        }

        // A locked Quote row is transient: roll back this batch and let Salesforce re-deliver it.
        if (rowLocked && EventBus.TriggerContext.currentContext().retries < MAX_RETRIES) {
            throw new EventBus.RetryableException('Quote row locked; retrying Slack approval.');
        }

        if (!tasks.isEmpty()) {
            for (Database.SaveResult r : Database.insert(tasks, false)) {
                if (!r.isSuccess()) System.debug(LoggingLevel.ERROR, 'Approval Task insert failed: ' + r.getErrors());
            }
        }
    }

    private static String label(Quote q) {
        return q.Name + (String.isBlank(q.QuoteNumber) ? '' : ' (#' + q.QuoteNumber + ')');
    }

    private static SlackApprovalUpdateJob.Reply ephemeral(Slack_Approval__e e, String text) {
        return new SlackApprovalUpdateJob.Reply(e.Response_Url__c, SlackApprovalUpdateJob.ephemeral(text));
    }

    private static SlackApprovalUpdateJob.Reply replaceOriginal(Slack_Approval__e e, String text) {
        return new SlackApprovalUpdateJob.Reply(e.Response_Url__c, SlackApprovalUpdateJob.replaceOriginal(text));
    }

    private static String slackDate() {
        Datetime n = System.now();
        return '<!date^' + (n.getTime() / 1000) + '^{date_short_pretty} at {time}|'
            + n.formatGmt('yyyy-MM-dd HH:mm') + ' UTC>';
    }

    private static Id toQuoteId(String s) {
        if (String.isBlank(s)) return null;
        try {
            Id i = Id.valueOf(s.trim());
            return i.getSObjectType() == Quote.SObjectType ? i : null;
        } catch (Exception e) {
            return null;
        }
    }
}
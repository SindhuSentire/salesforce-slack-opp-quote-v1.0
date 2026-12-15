public with sharing class QuoteApprovalSlackAction implements Queueable, Database.AllowsCallouts {

    public class Request {
        @InvocableVariable(required=true label='Quote Id') public Id quoteId;
    }
    public class Result {
        @InvocableVariable(label='Success') public Boolean success;
        @InvocableVariable(label='Message') public String message;
    }

    @InvocableMethod(label='Send Quote Approval to Slack'
        description='Sends a Slack DM with Approve and Reject buttons to the Slack user in Custom Label GM_Approver_Slack_Id.')
    public static List<Result> run(List<Request> requests) {
        List<Id> ids = new List<Id>();
        for (Request r : requests) {
            if (r.quoteId != null) ids.add(r.quoteId);
        }
        if (!ids.isEmpty()) System.enqueueJob(new QuoteApprovalSlackAction(ids));
        List<Result> out = new List<Result>();
        for (Request r : requests) {
            Result res = new Result();
            res.success = true;
            res.message = 'Approval request queued for Slack.';
            out.add(res);
        }
        return out;
    }

    private List<Id> quoteIds;
    public QuoteApprovalSlackAction(List<Id> quoteIds) { this.quoteIds = quoteIds; }

    public void execute(QueueableContext ctx) {
        String approver = SlackApprovalConfig.approverSlackId == null ? null : SlackApprovalConfig.approverSlackId.trim();
        if (String.isBlank(approver)) {
            System.debug(LoggingLevel.ERROR, 'Custom Label GM_Approver_Slack_Id is empty; no DM sent.');
            return;
        }

        List<Id> nowIds = new List<Id>();
        List<Id> later = new List<Id>();
        for (Id i : quoteIds) {
            if (nowIds.size() < 50) nowIds.add(i); else later.add(i);   // 1 callout per quote, max 100 per job
        }

        for (Quote q : [SELECT Id, Name, QuoteNumber, Status, GrandTotal, ExpirationDate,
                               Account.Name, Opportunity.Name, Opportunity.Owner.Name
                        FROM Quote WHERE Id IN :nowIds]) {
            try {
                Map<String, Object> msg = SlackApi.post('chat.postMessage', new Map<String, Object>{
                    'channel' => approver,                               // a user id = DM from the app
                    'text' => 'Quote approval needed: ' + q.Name,
                    'blocks' => blocks(q, '|' + approver) });
                if (msg.get('ok') != true) {
                    System.debug(LoggingLevel.ERROR, 'chat.postMessage to ' + approver + ' failed: ' + msg.get('error'));
                }
            } catch (Exception e) {
                System.debug(LoggingLevel.ERROR, 'QuoteApprovalSlackAction ' + q.Id + ': ' + e.getMessage());
            }
        }
        if (!later.isEmpty() && !Test.isRunningTest()) System.enqueueJob(new QuoteApprovalSlackAction(later));
    }

    private static List<Object> blocks(Quote q, String valueSuffix) {
        String link = URL.getOrgDomainUrl().toExternalForm() + '/' + q.Id;
        String total = q.GrandTotal == null ? '-' : q.GrandTotal.format();
        String expires = q.ExpirationDate == null ? '-' : q.ExpirationDate.format();
        String account = q.Account == null ? '-' : q.Account.Name;
        String opp = q.Opportunity == null ? '-' : q.Opportunity.Name;
        String owner = q.Opportunity == null ? '-' : q.Opportunity.Owner.Name;
        return new List<Object>{
            new Map<String, Object>{
                'type' => 'header',
                'text' => pt(('Quote approval needed: ' + q.Name).abbreviate(150)) },
            new Map<String, Object>{
                'type' => 'section',
                'text' => md('<' + link + '|' + esc(q.Name) + '>'
                    + (String.isBlank(q.QuoteNumber) ? '' : '  #' + q.QuoteNumber)),
                'fields' => new List<Object>{
                    md('*Account:*\n' + esc(account)),
                    md('*Opportunity:*\n' + esc(opp)),
                    md('*Grand Total:*\n' + total),
                    md('*Expires:*\n' + expires),
                    md('*Opp Owner:*\n' + esc(owner)),
                    md('*Status:*\n' + esc(q.Status)) } },
            new Map<String, Object>{
                'type' => 'actions',
                'block_id' => 'quote_approval',
                'elements' => new List<Object>{
                    button('quote_approve', 'Approve', 'primary', q.Id + valueSuffix),
                    button('quote_reject', 'Reject', 'danger', q.Id + valueSuffix) } }
        };
    }

    private static Map<String, Object> button(String actionId, String label, String style, String value) {
        return new Map<String, Object>{
            'type' => 'button', 'action_id' => actionId, 'style' => style,
            'text' => pt(label), 'value' => value };
    }

    private static Map<String, Object> pt(String t) { return new Map<String, Object>{ 'type' => 'plain_text', 'text' => t }; }
    private static Map<String, Object> md(String t) { return new Map<String, Object>{ 'type' => 'mrkdwn', 'text' => t }; }
    private static String esc(String s) {
        return s == null ? '' : s.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;');
    }
}
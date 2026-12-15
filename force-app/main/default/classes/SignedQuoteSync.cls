public with sharing class SignedQuoteSync {

    public class Outcome {
        public Id quoteId;
        public String quoteNumber;
        public Boolean synced = false;
        public String message;
    }

    private static final Integer MAX_BYTES = 5000000;
    private static List<String> skipNotes = new List<String>();   // why files were not accepted (shown to the user)

    public static List<Outcome> run(Set<Id> quoteIds) {
        String soql = 'SELECT Id, QuoteNumber, OpportunityId, Opportunity.Name, Opportunity.OwnerId, '
            + 'Opportunity.Slack_Channel_Id__c, Slack_Quote_Message_Ts__c, Slack_Quote_File_Id__c '
            + 'FROM Quote WHERE Slack_Quote_Message_Ts__c != null '   // any Status: shared on Slack and not yet signed
            + 'AND Signed_Quote_Received__c = null';
        if (quoteIds != null && !quoteIds.isEmpty()) soql += ' AND Id IN :quoteIds';
        soql += ' ORDER BY LastModifiedDate DESC LIMIT 10';
        List<Quote> quotes = Database.query(soql);

        List<Outcome> outs = new List<Outcome>();
        if (quotes.isEmpty()) return outs;

        // ---------- callouts ----------
        String ourTeam = SlackApi.teamId();
        Map<Id, Map<String, Object>> fileByQuote = new Map<Id, Map<String, Object>>();
        Map<Id, Blob> dataByQuote = new Map<Id, Blob>();
        Map<Id, Outcome> outByQuote = new Map<Id, Outcome>();

        for (Quote q : quotes) {
            Outcome o = new Outcome();
            o.quoteId = q.Id;
            o.quoteNumber = q.QuoteNumber;
            outByQuote.put(q.Id, o);
            outs.add(o);
            try {
                skipNotes.clear();
                Map<String, Object> f = findSignedFile(q, ourTeam);
                if (f == null) {
                    o.message = 'Quote ' + q.QuoteNumber + ': no signed file in the Slack thread yet.'
                        + (skipNotes.isEmpty() ? ' (no file replies from people in the quote thread)' : ' Checked: ' + String.join(skipNotes, '; '));
                    continue;
                }
                Object sz = f.get('size');
                if (sz != null && Integer.valueOf(String.valueOf(sz)) > MAX_BYTES) {
                    o.message = 'Quote ' + q.QuoteNumber + ': signed file is larger than 5 MB. Please ask for a smaller PDF.';
                    continue;
                }
                dataByQuote.put(q.Id, SlackApi.download((String) f.get('url_private_download')));
                fileByQuote.put(q.Id, f);
            } catch (Exception e) {
                o.message = 'Quote ' + q.QuoteNumber + ': ' + e.getMessage();
            }
        }
        if (fileByQuote.isEmpty()) return outs;

        // ---------- DML ----------
        Map<Id, Quote> quoteById = new Map<Id, Quote>(quotes);
        Map<Id, ContentVersion> cvByQuote = new Map<Id, ContentVersion>();
        for (Id qid : fileByQuote.keySet()) {
            Map<String, Object> f = fileByQuote.get(qid);
            String name = String.valueOf(f.get('name'));
            cvByQuote.put(qid, new ContentVersion(
                Title = 'Signed Quote ' + quoteById.get(qid).QuoteNumber,
                PathOnClient = String.isBlank(name) ? 'signed-quote.pdf' : name,
                VersionData = dataByQuote.get(qid),
                FirstPublishLocationId = qid));
        }
        insert cvByQuote.values();

        Map<Id, Id> docByCv = new Map<Id, Id>();
        for (ContentVersion cv : [SELECT Id, ContentDocumentId FROM ContentVersion WHERE Id IN :cvByQuote.values()]) {
            docByCv.put(cv.Id, cv.ContentDocumentId);
        }

        List<ContentDocumentLink> links = new List<ContentDocumentLink>();
        List<Quote> quoteUpdates = new List<Quote>();
        List<Task> tasks = new List<Task>();
        List<SlackPostJob.Msg> posts = new List<SlackPostJob.Msg>();

        for (Id qid : fileByQuote.keySet()) {
            Quote q = quoteById.get(qid);
            Map<String, Object> f = fileByQuote.get(qid);
            links.add(new ContentDocumentLink(LinkedEntityId = q.OpportunityId,
                ContentDocumentId = docByCv.get(cvByQuote.get(qid).Id), ShareType = 'V', Visibility = 'AllUsers'));
            quoteUpdates.add(new Quote(Id = qid, Signed_Quote_Received__c = System.now(),Status = 'Accepted',   // Status is left as it is
                Slack_Signed_File_Id__c = (String) f.get('id'), Slack_Sync_Error__c = null));
            tasks.add(new Task(WhatId = q.OpportunityId, OwnerId = q.Opportunity.OwnerId,
                Subject = 'Signed quote received: ' + q.QuoteNumber,
                Description = 'Signed file "' + f.get('name') + '" uploaded in Slack by <@' + f.get('_uploader')
                    + '>. Saved on the Quote and Opportunity.',
                Status = 'Completed', ActivityDate = Date.today()));
            posts.add(new SlackPostJob.Msg(q.Opportunity.Slack_Channel_Id__c,
                ':white_check_mark: Thank you! Signed quote *' + q.QuoteNumber + '* received and recorded. '
                + 'Our team will be in touch about scheduling the installation.',
                q.Slack_Quote_Message_Ts__c));
            Outcome o = outByQuote.get(qid);
            o.synced = true;
            o.message = 'Quote ' + q.QuoteNumber + ': signed file "' + f.get('name')
                + '" saved to Salesforce, confirmation posted in Slack.';
        }
        insert links;
        update quoteUpdates;
        insert tasks;
        System.enqueueJob(new SlackPostJob(posts));
        return outs;
    }

    private static Map<String, Object> findSignedFile(Quote q, String ourTeam) {
        String channel = q.Opportunity.Slack_Channel_Id__c;
        String ts = q.Slack_Quote_Message_Ts__c;
        List<Object> candidates = new List<Object>();

        Map<String, Object> rep = SlackApi.get('conversations.replies',
            new Map<String, String>{ 'channel' => channel, 'ts' => ts, 'limit' => '100' });
        if (rep.get('ok') == true) candidates.addAll((List<Object>) rep.get('messages'));
        else skipNotes.add('cannot read the thread: ' + rep.get('error'));
        Map<String, Object> hist = SlackApi.get('conversations.history',
            new Map<String, String>{ 'channel' => channel, 'oldest' => ts, 'limit' => '100' });
        if (hist.get('ok') == true) candidates.addAll((List<Object>) hist.get('messages'));

        Map<String, Object> best;
        Decimal bestTs = 0;
        for (Object o : candidates) {
            Map<String, Object> m = (Map<String, Object>) o;
            if (m.get('bot_id') != null || m.get('files') == null) continue;
            Boolean inThread = ts.equals((String) m.get('thread_ts')) && !ts.equals((String) m.get('ts'));
            String team = (String) m.get('user_team');
            if (team == null) team = (String) m.get('team');
            Boolean external = team != null && ourTeam != null && team != ourTeam;

            for (Object fo : (List<Object>) m.get('files')) {
                Map<String, Object> f = (Map<String, Object>) fo;
                if (f.get('url_private_download') == null && f.get('id') != null) {   // Slack Connect: hidden file details
                    Map<String, Object> info = SlackApi.get('files.info',
                        new Map<String, String>{ 'file' => (String) f.get('id') });
                    if (info.get('ok') == true) f = (Map<String, Object>) info.get('file');
                }
                String fname = String.valueOf(f.get('name'));
                if (f.get('id') == q.Slack_Quote_File_Id__c) continue;                       // our own quote PDF
                if (f.get('url_private_download') == null) { skipNotes.add(fname + ' has no download link (the bot token needs files:read)'); continue; }
                String mime = String.valueOf(f.get('mimetype'));
                if (mime == null || !(mime == 'application/pdf' || mime.startsWith('image/'))) { skipNotes.add(fname + ' is not a PDF or image'); continue; }
                Boolean looksSigned = fname != null && fname.toLowerCase().contains('sign');
                // Any person's PDF/image reply in the quote thread counts (customer or internal tester, any file name).
                // Outside the thread, the file name must contain "sign".
                if (!(inThread || looksSigned)) continue;
                Decimal mts = Decimal.valueOf((String) m.get('ts'));
                if (mts > bestTs) {
                    bestTs = mts;
                    best = f.clone();
                    best.put('_uploader', m.get('user'));
                }
            }
        }
        return best;
    }
}
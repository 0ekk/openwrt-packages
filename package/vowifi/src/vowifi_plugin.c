/*
 * charon plugin for the VoWiFi tunnel (docs/plans/2026-12-19-vowifi.md):
 *  - an EAP-AKA card backed by the USIM in the LTE modem: "<command> RAND AUTN" prints "RES CK IK" or "AUTS x" in hex;
 *  - the APN as IDr in the first IKE_AUTH request (3GPP TS 24.302 7.2.2), so that remote.id can stay %any;
 *  - the tunnel state for the IMS client: virtual IPs and P-CSCF addresses, as JSON, while the CHILD_SA is up.
 * Settings: charon.plugins.vowifi.command, .apn, .state. One tunnel per charon.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#include <stdio.h>
#include <unistd.h>

#include <daemon.h>
#include <plugins/plugin.h>
#include <collections/linked_list.h>
#include <threading/mutex.h>
#include <encoding/payloads/id_payload.h>
#include <encoding/payloads/cp_payload.h>
#include <simaka_manager.h>
#include <simaka_card.h>

static struct {
	plugin_t plugin;
	simaka_card_t card;
	listener_t listener;
	char *command, *apn, *state;
	mutex_t *mutex;
	/* AUTS from the last sequence number failure, for resync() */
	char rand[AKA_RAND_LEN], auts[AKA_AUTS_LEN];
	bool have_auts;
	/* P-CSCF addresses (host_t) of the current IKE_SA */
	linked_list_t *pcscf;
} vw;

static void tohex(char *out, const char *in, int n)
{
	int i;

	for (i = 0; i < n; i++)
		sprintf(out + 2 * i, "%02X", (unsigned char)in[i]);
}

/* Hex string to bytes; their number, or 0 if s is not hex or longer than max bytes. */
static int unhex(const char *s, char *out, int max)
{
	int n = strlen(s), i;
	unsigned int b;

	if (n % 2 || n / 2 > max || (int)strspn(s, "0123456789abcdefABCDEF") != n)
		return 0;
	for (i = 0; i < n / 2; i++)
	{
		sscanf(s + 2 * i, "%2x", &b);
		out[i] = b;
	}
	return n / 2;
}

/* Runs the helper for RAND and AUTN; the words of its first line in tok, their number as result. */
static int helper(char *rand, char *autn, char *line, int len, char *tok[3])
{
	char cmd[512], r[2 * AKA_RAND_LEN + 1], a[2 * AKA_AUTN_LEN + 1], *t, *save = NULL;
	FILE *f;
	int n = 0;

	tohex(r, rand, AKA_RAND_LEN);
	tohex(a, autn, AKA_AUTN_LEN);
	snprintf(cmd, sizeof(cmd), "%s %s %s", vw.command, r, a);
	line[0] = '\0';
	f = popen(cmd, "r");
	if (!f)
		return 0;
	if (!fgets(line, len, f))
		line[0] = '\0';
	pclose(f);
	for (t = strtok_r(line, " \t\r\n", &save); t && n < 3; t = strtok_r(NULL, " \t\r\n", &save))
		tok[n++] = t;
	return n;
}

static status_t get_quintuplet(simaka_card_t *card, identification_t *id,
							   char rand[AKA_RAND_LEN], char autn[AKA_AUTN_LEN],
							   char ck[AKA_CK_LEN], char ik[AKA_IK_LEN],
							   char res[AKA_RES_MAX], int *res_len)
{
	char line[256], *tok[3];
	status_t status = FAILED;
	int n = helper(rand, autn, line, sizeof(line), tok);

	if (n == 3 && (*res_len = unhex(tok[0], res, AKA_RES_MAX)) >= 4 &&
		unhex(tok[1], ck, AKA_CK_LEN) == AKA_CK_LEN &&
		unhex(tok[2], ik, AKA_IK_LEN) == AKA_IK_LEN)
	{
		status = SUCCESS;
	}
	else if (n == 2 && streq(tok[0], "AUTS"))
	{
		vw.mutex->lock(vw.mutex);
		vw.have_auts = unhex(tok[1], vw.auts, AKA_AUTS_LEN) == AKA_AUTS_LEN;
		memcpy(vw.rand, rand, AKA_RAND_LEN);
		status = vw.have_auts ? INVALID_STATE : FAILED;
		vw.mutex->unlock(vw.mutex);
		DBG1(DBG_IKE, "vowifi: USIM reports a sequence number failure");
	}
	else
	{
		DBG1(DBG_IKE, "vowifi: no AKA answer from the USIM (%s)", vw.command);
	}
	memwipe(line, sizeof(line));
	return status;
}

static bool resync(simaka_card_t *card, identification_t *id,
				   char rand[AKA_RAND_LEN], char auts[AKA_AUTS_LEN])
{
	bool ok;

	vw.mutex->lock(vw.mutex);
	ok = vw.have_auts && memeq(vw.rand, rand, AKA_RAND_LEN);
	if (ok)
		memcpy(auts, vw.auts, AKA_AUTS_LEN);
	vw.have_auts = FALSE;
	vw.mutex->unlock(vw.mutex);
	return ok;
}

static void collect_pcscf(message_t *msg)
{
	enumerator_t *e, *a;
	payload_t *p;
	configuration_attribute_t *attr;

	e = msg->create_payload_enumerator(msg);
	while (e->enumerate(e, &p))
	{
		if (p->get_type(p) != PLV2_CONFIGURATION)
			continue;
		a = ((cp_payload_t*)p)->create_attribute_enumerator((cp_payload_t*)p);
		while (a->enumerate(a, &attr))
		{
			int type = attr->get_type(attr);
			chunk_t c = attr->get_chunk(attr);
			host_t *h;

			if (type != P_CSCF_IP4_ADDRESS && type != P_CSCF_IP6_ADDRESS)
				continue;
			/* some ePDGs append a prefix length to the IPv6 address */
			if (type == P_CSCF_IP6_ADDRESS && c.len > 16)
				c.len = 16;
			h = host_create_from_chunk(type == P_CSCF_IP4_ADDRESS ? AF_INET : AF_INET6, c, 0);
			if (h)
			{
				vw.mutex->lock(vw.mutex);
				vw.pcscf->insert_last(vw.pcscf, h);
				vw.mutex->unlock(vw.mutex);
			}
		}
		a->destroy(a);
	}
	e->destroy(e);
}

static bool message(listener_t *l, ike_sa_t *ike_sa, message_t *msg, bool incoming, bool plain)
{
	identification_t *apn;

	if (!plain || msg->get_exchange_type(msg) != IKE_AUTH)
		return TRUE;
	if (!incoming && msg->get_request(msg) && msg->get_payload(msg, PLV2_ID_INITIATOR))
	{
		/* the first IKE_AUTH request of a new IKE_SA */
		vw.mutex->lock(vw.mutex);
		vw.pcscf->destroy_offset(vw.pcscf, offsetof(host_t, destroy));
		vw.pcscf = linked_list_create();
		vw.mutex->unlock(vw.mutex);
		if (vw.apn[0] && !msg->get_payload(msg, PLV2_ID_RESPONDER))
		{
			apn = identification_create_from_string(vw.apn);
			msg->add_payload(msg, (payload_t*)id_payload_create_from_identification(PLV2_ID_RESPONDER, apn));
			apn->destroy(apn);
		}
	}
	if (incoming && !msg->get_request(msg))
		collect_pcscf(msg);
	return TRUE;
}

static void write_hosts(FILE *f, const char *name, enumerator_t *e)
{
	host_t *h;
	char *sep = "";

	fprintf(f, "\"%s\":[", name);
	while (e->enumerate(e, &h))
	{
		fprintf(f, "%s\"%H\"", sep, h);
		sep = ",";
	}
	fprintf(f, "]");
	e->destroy(e);
}

static bool child_updown(listener_t *l, ike_sa_t *ike_sa, child_sa_t *child, bool up)
{
	char tmp[PATH_MAX];
	FILE *f;

	if (!up)
	{
		unlink(vw.state);
		return TRUE;
	}
	snprintf(tmp, sizeof(tmp), "%s.tmp", vw.state);
	f = fopen(tmp, "w");
	if (!f)
	{
		DBG1(DBG_IKE, "vowifi: cannot write %s", tmp);
		return TRUE;
	}
	fprintf(f, "{");
	write_hosts(f, "ip", ike_sa->create_virtual_ip_enumerator(ike_sa, TRUE));
	fprintf(f, ",");
	vw.mutex->lock(vw.mutex);
	write_hosts(f, "pcscf", vw.pcscf->create_enumerator(vw.pcscf));
	vw.mutex->unlock(vw.mutex);
	fprintf(f, ",\"if_id\":%u}\n", child->get_if_id(child, TRUE));
	fclose(f);
	rename(tmp, vw.state);
	return TRUE;
}

static bool ike_updown(listener_t *l, ike_sa_t *ike_sa, bool up)
{
	if (!up)
		unlink(vw.state);
	return TRUE;
}

static void *get_card(plugin_t *plugin)
{
	return &vw.card;
}

static int get_features(plugin_t *plugin, plugin_feature_t *features[])
{
	static plugin_feature_t f[] = {
		PLUGIN_CALLBACK(simaka_manager_register, get_card),
			PLUGIN_PROVIDE(CUSTOM, "aka-card"),
				PLUGIN_DEPENDS(CUSTOM, "aka-manager"),
	};
	*features = f;
	return countof(f);
}

static char *get_name(plugin_t *plugin)
{
	return "vowifi";
}

static void destroy(plugin_t *plugin)
{
	charon->bus->remove_listener(charon->bus, &vw.listener);
	vw.pcscf->destroy_offset(vw.pcscf, offsetof(host_t, destroy));
	vw.mutex->destroy(vw.mutex);
	free(vw.command);
	free(vw.apn);
	free(vw.state);
	memwipe(&vw, sizeof(vw));
}

PLUGIN_DEFINE(vowifi)
{
	memset(&vw, 0, sizeof(vw));
	vw.plugin.get_name = get_name;
	vw.plugin.get_features = get_features;
	vw.plugin.destroy = destroy;
	vw.card.get_triplet = (void*)return_false;
	vw.card.get_quintuplet = get_quintuplet;
	vw.card.resync = resync;
	vw.card.get_pseudonym = (void*)return_null;
	vw.card.set_pseudonym = (void*)nop;
	vw.card.get_reauth = (void*)return_null;
	vw.card.set_reauth = (void*)nop;
	vw.listener.message = message;
	vw.listener.child_updown = child_updown;
	vw.listener.ike_updown = ike_updown;
	vw.command = strdup(lib->settings->get_str(lib->settings, "%s.plugins.vowifi.command",
											   "/usr/libexec/vowifi/usim-aka", lib->ns));
	vw.apn = strdup(lib->settings->get_str(lib->settings, "%s.plugins.vowifi.apn", "ims", lib->ns));
	vw.state = strdup(lib->settings->get_str(lib->settings, "%s.plugins.vowifi.state",
											 "/var/run/vowifi/tunnel.json", lib->ns));
	vw.mutex = mutex_create(MUTEX_TYPE_DEFAULT);
	vw.pcscf = linked_list_create();
	charon->bus->add_listener(charon->bus, &vw.listener);
	return &vw.plugin;
}

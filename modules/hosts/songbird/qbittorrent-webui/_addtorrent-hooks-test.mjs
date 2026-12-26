// Checks that addtorrent-hooks.js percent-encodes webseed URLs before joining
// them with "|", matching stock addwebseeds.html and addWebSeedsAction().
import assert from "node:assert/strict";
import fs from "node:fs";
import vm from "node:vm";

const scriptPath = process.argv[2];
assert.ok(scriptPath, "expected path to addtorrent-hooks.js");
const source = fs.readFileSync(scriptPath, "utf8");

async function runMerge(search, emit) {
	const posts = [];
	const listeners = new Map();
	const fakeFetch = async (url, init) => {
		const target = String(url);
		if (target.startsWith("api/v2/torrents/fetchMetadata")) {
			const payload = {
				infohash_v1: "a".repeat(40),
				trackers: [],
				webseeds: [],
			};
			return {
				ok: true,
				status: 200,
				clone: () => ({ json: async () => payload }),
				json: async () => payload,
			};
		}
		if (target.startsWith("api/v2/torrents/info")) {
			return {
				ok: true,
				status: 200,
				json: async () => [
					{
						hash: "abc",
						name: "Test",
						infohash_v1: "a".repeat(40),
						private: false,
					},
				],
			};
		}
		posts.push({ url: target, urls: init?.body?.get("urls") ?? "" });
		return { ok: true, status: 200, text: async () => "" };
	};
	const fakeWindow = {
		origin: "http://127.0.0.1:8989",
		parent: {
			document: {
				getElementById: () => ({ setAttribute() {}, removeAttribute() {} }),
			},
			qBittorrent: { Client: { closeFrameWindow() {} } },
		},
		fetch: fakeFetch,
		addEventListener: (type, fn) => listeners.set(type, fn),
	};
	const context = vm.createContext({
		window: fakeWindow,
		fetch: fakeFetch,
		location: {
			search,
			href: `http://127.0.0.1:8989/addtorrent.html${search}`,
		},
		URL,
		URLSearchParams,
		AbortSignal,
		Request,
		confirm: () => true,
		alert: (message) => {
			throw new Error(`unexpected alert: ${message}`);
		},
		console,
	});
	vm.runInContext(source, context);
	await emit(listeners, context);
	await new Promise((resolve) => setTimeout(resolve, 25));
	const webseedPost = posts.find(
		(post) => post.url === "api/v2/torrents/addWebSeeds",
	);
	assert.ok(webseedPost, "expected POST to api/v2/torrents/addWebSeeds");
	return webseedPost.urls.split("|").map(decodeURIComponent);
}

// 1. Uploaded .torrent metadata containing %20, |, and %23.
const torrentSeeds = [
	"https://archive.org/download/item/My%20File.iso",
	"https://example.com/a|b?x=1%232",
];
const fromTorrent = await runMerge(
	"?windowId=uploadPage-1",
	async (listeners) => {
		listeners.get("message")({
			origin: "http://127.0.0.1:8989",
			data: {
				type: "addtorrent_metadata",
				metadata: {
					infohash_v1: "a".repeat(40),
					trackers: [],
					webseeds: torrentSeeds,
				},
			},
		});
	},
);
assert.deepEqual(fromTorrent, torrentSeeds);

// 2. Magnet link whose ws parameter decodes to a URL containing %20.
const magnet =
	"magnet:?xt=urn:btih:" +
	"a".repeat(40) +
	"&ws=" +
	encodeURIComponent("https://example.com/My%20File.iso");
const fromMagnet = await runMerge(
	`?windowId=uploadPage-2&source=${encodeURIComponent(magnet)}`,
	async (_listeners, context) => {
		await context.window.fetch("api/v2/torrents/fetchMetadata");
	},
);
assert.deepEqual(fromMagnet, ["https://example.com/My%20File.iso"]);

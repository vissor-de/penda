// Step 4.3: full state hashes of standard scenes from the engine before 4.3 (step 4.2 code),
// default settings. ToolOptionsTests checks the 4.3 engine reproduces them exactly.
// Step RP2: marbling and suminagashi re-pinned (canonical state only, settled for the pin with
// settleForPin; each proved equal to a whole exact evaluation, MarblingDropTests).
enum PinnedHashes {
    /// The pins before step OL1, which OilLookTests proves come back exactly with OL1 switched off.
    static let beforeOL1: [(scene: String, hash: String)] = [
        ("drops", "f7f92dacc9a7ce51c5e1d3708db6e5d5d729cf119dc4df11e3fc82f3dcb22a89"),
        ("stir", "90d612c392dc02796844da3eaaf48d725636c164bbb42da5dade0036b0a92162"),
        ("pen", "b1542caff8d146e87ef141e3952431736542a65d3c25ec2e4cc07c1660b03307"),
        ("pencil", "cc7c4746d8f8a33eeef4639b363b63b2f1bf3d87699cb6215b492f5ecc820796"),
        ("silk", "a939c03123f56011ab06dbc9571946a1f805fc692e39cd0ee2ad46f5683115ee"),
        ("canvas-knife", "0235b9c0fe4754a4a33d029e8aa867b7861a89e0ffafed8ef2320c08f6d5ec4e"),
        ("marbling", "f6c77905b96765a8439854d1e448d852c5e144df6f999d41c223ae69e417a743"),
        ("brushtypes", "5f1ffe791b5a32e28f9fb87192da9a80b2044bced41ec8e7e059e8bb4cfff077"),
        ("strokes", "6ab179eb85196fef5283990e417cdaaaca1fdc64e73e0bd5d530a9f73ac85c35"),
        ("oil", "e3183a82f20528996ba9b117104d8ec8eff23e51270e267e0b2f88e9f019121a"),
        ("suminagashi", "81d89fb55375f979f65064326fa8cf6c9d529ba91bd51a32987d38c26b39a051"),
        ("blot", "2d5c96dcce5329fb08a341e51f654de7202d64956b39851d294bb884457866ec"),
    ]

    static let scenes: [(scene: String, hash: String)] = [
        ("drops", "f7f92dacc9a7ce51c5e1d3708db6e5d5d729cf119dc4df11e3fc82f3dcb22a89"),
        ("stir", "90d612c392dc02796844da3eaaf48d725636c164bbb42da5dade0036b0a92162"),
        ("pen", "b1542caff8d146e87ef141e3952431736542a65d3c25ec2e4cc07c1660b03307"),
        ("pencil", "cc7c4746d8f8a33eeef4639b363b63b2f1bf3d87699cb6215b492f5ecc820796"),
        ("silk", "a939c03123f56011ab06dbc9571946a1f805fc692e39cd0ee2ad46f5683115ee"),
        ("canvas-knife", "0235b9c0fe4754a4a33d029e8aa867b7861a89e0ffafed8ef2320c08f6d5ec4e"),
        ("marbling", "f6c77905b96765a8439854d1e448d852c5e144df6f999d41c223ae69e417a743"),
        ("brushtypes", "5f1ffe791b5a32e28f9fb87192da9a80b2044bced41ec8e7e059e8bb4cfff077"),
        ("strokes", "6ab179eb85196fef5283990e417cdaaaca1fdc64e73e0bd5d530a9f73ac85c35"),
        // Step OL0: the pre-OL1 pin again (OilLook.ol1 off by default). With OL1 on the oil scene
        // reads e5f56ba182ce8df734002f3e7aba429ff9fad10806260bc52dc91d516e01d4c8 (OilLookTests).
        ("oil", "e3183a82f20528996ba9b117104d8ec8eff23e51270e267e0b2f88e9f019121a"),
        ("suminagashi", "81d89fb55375f979f65064326fa8cf6c9d529ba91bd51a32987d38c26b39a051"),
        ("blot", "2d5c96dcce5329fb08a341e51f654de7202d64956b39851d294bb884457866ec"),
    ]
}
